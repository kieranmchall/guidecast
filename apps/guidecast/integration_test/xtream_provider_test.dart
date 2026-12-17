import 'dart:io';

import 'package:account_data/account_data.dart';
import 'package:account_domain/account_domain.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  test(
    'authenticate and retrieve the Xtream catalogue',
    _checkProvider,
    skip: Platform.environment['GUIDECAST_RUN_XTREAM'] == '1'
        ? false
        : 'Set GUIDECAST_RUN_XTREAM=1 to contact the provider.',
    timeout: const Timeout(Duration(minutes: 10)),
  );
}

String _required(String key) {
  final value = Platform.environment[key];
  if (value == null || value.isEmpty) fail('Missing $key.');
  return value;
}

// Restrict the live test to metadata even if the repositories add more calls.
final class _MetadataClient implements NetworkClient {
  _MetadataClient(this.base, OriginPolicy policy, this.onStage)
    : _client = createNetworkClient(
        policy,
        limits: NetworkLimits(maxRetries: 0, maxRedirects: 0),
      );

  final Uri base;
  final NetworkClient _client;
  final void Function(String) onStage;

  @override
  NetworkCall send(NetworkRequest request) {
    final uri = request.uri;
    if (request.method != NetworkMethod.get ||
        uri.origin != base.origin ||
        uri.path != '${base.path}/player_api.php') {
      throw NetworkFailure.refused;
    }
    // Report only fixed labels. Never interpolate an untrusted action or URI.
    onStage(switch (uri.queryParameters['action']) {
      null => 'Authentication',
      'get_live_categories' => 'Live TV categories',
      'get_live_streams' => 'Live TV listings',
      'get_vod_categories' => 'Movie categories',
      'get_vod_streams' => 'Movie listings',
      'get_series_categories' => 'Series categories',
      'get_series' => 'Series listings',
      _ => throw NetworkFailure.refused,
    });
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}

Future<void> _checkProvider() async {
  final input = Login(
    _required('XTREAM_BASE_URL'),
    _required('XTREAM_USERNAME'),
    _required('XTREAM_PASSWORD'),
  );
  final ProviderLogin login;
  try {
    login = input.validate();
  } on SignInFailure catch (error) {
    fail('Login validation failed (${error.name}).');
  }
  // Bind consent to this exact base so it cannot follow a provider change.
  final approved = Platform.environment['GUIDECAST_APPROVED_HTTP_BASE'];
  if (login.insecureOrigin != null && approved != input.address) {
    fail('HTTP requires explicit approval for this provider base.');
  }

  final vault = FakeVaultStore().open(VaultAccount.generate());
  addTearDown(vault.close);
  var stage = 'Authentication';
  NetworkClient connect(OriginPolicy policy) =>
      _MetadataClient(login.server, policy, (label) => stage = label);
  final accounts = XtreamAccounts(vault, connect, now: DateTime.now);
  addTearDown(accounts.cancel);

  try {
    await accounts.authenticate(login, approvedOrigin: login.insecureOrigin);

    stage = 'Catalogue setup';
    final network = connect(accounts.activePolicy);
    addTearDown(network.close);
    final database = MemoryDatabase();
    addTearDown(database.close);
    final catalogue = XtreamCatalogue(database, network, vault);
    addTearDown(catalogue.cancel);

    var hasListings = false;
    for (final shelf in Shelf.values) {
      stage = 'Catalogue import (${shelf.name})';
      await catalogue.importSection(shelf).drain<void>();
      final page = catalogue.read(shelf, 0, 1);
      if (page.lastSuccess == null || page.total == null) {
        throw ImportFailure.storage;
      }
      if (page.items.isNotEmpty) hasListings = true;
    }
    stage = 'Catalogue retrieval';
    if (!hasListings) throw ImportFailure.unexpectedEmpty;
  } on SignInFailure catch (error) {
    fail('$stage failed (${error.name}).');
  } on ImportFailure catch (error) {
    fail('$stage failed (${error.name}).');
  } catch (_) {
    // Parser and transport exceptions can include the request or response.
    fail('$stage failed.');
  }
}
