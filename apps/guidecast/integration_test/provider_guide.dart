import 'dart:io';

import 'package:account_domain/account_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:vault_core/vault_core.dart';

/// Only a single, exact XMLTV request. No authentication probe, redirects,
/// retries, media or database, even if the repository changes later.
final class _OnlyGuide implements NetworkClient {
  _OnlyGuide(this.login)
    : _client = createNetworkClient(
        OriginPolicy(
          consentedHttp: [if (login.server.scheme == 'http') login.server],
        ),
        limits: NetworkLimits(maxRetries: 0, maxRedirects: 0),
      );
  final ProviderLogin login;
  final NetworkClient _client;
  bool used = false;
  @override
  NetworkCall send(NetworkRequest request) {
    final expected = login.server.replace(
      path: '${login.server.path}/xmltv.php',
      queryParameters: {'username': login.username, 'password': login.password},
    );
    if (used ||
        request.method != NetworkMethod.get ||
        request.headers.isNotEmpty ||
        request.uri != expected)
      throw NetworkFailure.refused;
    used = true;
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}

Future<void> main(List<String> args) async {
  _OnlyGuide? client;
  GuideTransfer? transfer;
  try {
    final env = Platform.environment;
    if (args.isNotEmpty ||
        env.containsKey('CI') ||
        env.containsKey('GITHUB_ACTIONS')) {
      stdout.writeln('Guide not run (refused)');
      exitCode = 64;
      return;
    }
    const keys = ['XTREAM_BASE_URL', 'XTREAM_USERNAME', 'XTREAM_PASSWORD'];
    if (keys.any((key) => (env[key] ?? '').trim().isEmpty)) {
      stdout.writeln('Guide not run (unconfigured)');
      exitCode = 77;
      return;
    }
    final login = Login(
      env[keys.first]!,
      env[keys[1]]!,
      env[keys.last]!,
    ).validate();
    final check = client = _OnlyGuide(login);
    final batch = GuideLoad((_) {}, (_) {}, () {});
    transfer = GuideTransfer(check);
    await transfer.import(
      ProviderCredentials(
        login.server.toString(),
        login.username,
        login.password,
      ),
      batch,
    );
    if (!check.used) throw GuideFailure.invalid;
    batch.commit(DateTime.now().toUtc());
    stdout.writeln('Guide passed');
  } catch (error) {
    final kind =
        transfer?.problem?.name ??
        (error is GuideFailure
            ? error.name
            : error == DatabaseFailure.invalid
            ? 'invalid'
            : 'setup');
    stdout.writeln('Guide failed ($kind)');
    exitCode = 1;
  } finally {
    client?.close();
  }
}
