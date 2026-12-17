import 'dart:async';
import 'dart:io';

import 'package:account_data/account_data.dart';
import 'package:account_domain/account_domain.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

const _keys = ['XTREAM_BASE_URL', 'XTREAM_USERNAME', 'XTREAM_PASSWORD'];

// The private validation job supplies the runtime environment. Never let
// the ordinary CI job turn into a live test, even if misconfigured.
Future<void> main(List<String> args) async {
  try {
    final env = Platform.environment;
    if (args.isNotEmpty ||
        env.containsKey('CI') ||
        env.containsKey('GITHUB_ACTIONS')) {
      stdout.writeln('Provider not run (refused)');
      exitCode = 64;
      return;
    }
    final missing = _keys.where((key) => (env[key] ?? '').trim().isEmpty);
    if (missing.isNotEmpty) {
      stdout.writeln('Provider not run (missing ${missing.join(', ')})');
      exitCode = 77;
      return;
    }
    final login = Login(
      env[_keys[0]]!,
      env[_keys[1]]!,
      env[_keys[2]]!,
    ).validate();
    await _Check(login).run();
  } catch (_) {
    // Never forward parser, filesystem, transport or native diagnostics.
    stdout.writeln('Provider failed (setup)');
    exitCode = 1;
  }
}

// Share the sequence across the short-lived sign-in and catalogue clients.
// A retry, extra argument or out-of-order request must fail before dispatch.
final class _MetadataClient implements NetworkClient {
  _MetadataClient(this.check, OriginPolicy policy)
    : _client = createNetworkClient(
        policy,
        limits: NetworkLimits(maxRetries: 0, maxRedirects: 0),
      );

  final _Check check;
  final NetworkClient _client;

  @override
  NetworkCall send(NetworkRequest request) {
    final login = check.login;
    if (check.cancelled || check.actions.isEmpty) throw NetworkFailure.refused;
    final action = check.actions.first;
    final expected = login.server.replace(
      path: '${login.server.path}/player_api.php',
      queryParameters: {
        'username': login.username,
        'password': login.password,
        if (action != null) 'action': action,
      },
    );
    if (request.method != NetworkMethod.get ||
        request.uri != expected ||
        request.headers.isNotEmpty) {
      throw NetworkFailure.refused;
    }
    check.actions.removeAt(0);
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}

final class _Check {
  _Check(this.login);
  final ProviderLogin login;
  final actions = [
    null,
    'get_live_categories',
    'get_live_streams',
    'get_vod_categories',
    'get_vod_streams',
    'get_series_categories',
    'get_series',
  ];
  bool cancelled = false;
  final vault = FakeVaultStore().open(VaultAccount.generate());
  late final accounts = XtreamAccounts(vault, connect, now: DateTime.now);
  NetworkClient? network;
  LocalDatabase? database;
  XtreamCatalogue? catalogue;
  Directory? directory;

  NetworkClient connect(OriginPolicy policy) => _MetadataClient(this, policy);

  void cancel(ProcessSignal signal) {
    cancelled = true;
    accounts.cancel();
    catalogue?.cancel();
  }

  Future<void> run() async {
    final signals = <StreamSubscription<ProcessSignal>>[];
    var stage = 'Authentication';
    try {
      for (final signal in [
        ProcessSignal.sigint,
        if (!Platform.isWindows) ProcessSignal.sigterm,
      ]) {
        signals.add(signal.watch().listen(cancel));
      }
      await accounts.authenticate(login, approvedOrigin: login.insecureOrigin);
      if (cancelled) throw SignInFailure.cancelled;
      // The dedicated account allows just one stream. Never disturb a viewer.
      if (accounts.connectionInUse == null) throw SignInFailure.malformed;
      if (accounts.connectionInUse!) {
        stdout.writeln('Authentication stopped (busy)');
        exitCode = 1;
        return;
      }
      stdout.writeln('Authentication passed');
      stage = 'Storage';
      directory = Directory.systemTemp.createTempSync('guidecast_check_');
      database = openLocalDatabase('${directory!.path}/catalogue.sqlite');
      network = connect(accounts.activePolicy);
      final repository = catalogue = XtreamCatalogue(
        database!,
        network!,
        vault,
      );
      for (final shelf in Shelf.values) {
        stage = switch (shelf) {
          Shelf.live => 'Live catalogue',
          Shelf.movies => 'Movie catalogue',
          Shelf.series => 'Series catalogue',
        };
        var count = 0;
        await for (final progress in repository.importSection(shelf)) {
          count = progress;
        }
        if (cancelled) throw ImportFailure.cancelled;
        final page = repository.read(shelf, 0, 1);
        if (page.lastSuccess == null ||
            page.total != count ||
            page.items.isEmpty != (count == 0) ||
            page.items.any(
              (item) => item.id.shelf != shelf || item.title.isEmpty,
            )) {
          throw ImportFailure.storage;
        }
        stdout.writeln('$stage ${count == 0 ? 'empty' : 'passed'}');
      }
      if (actions.isNotEmpty) throw ImportFailure.blocked;
    } catch (error) {
      final category = cancelled
          ? 'cancelled'
          : switch (error) {
              SignInFailure() => error.name,
              ImportFailure() => error.name,
              DatabaseFailure() => 'storage',
              _ => 'unexpected',
            };
      stdout.writeln('$stage failed ($category)');
      exitCode = 1;
    } finally {
      // Always attempt every cleanup, even if an earlier one fails.
      for (final release in <FutureOr<void> Function()>[
        accounts.cancel,
        if (catalogue != null) catalogue!.cancel,
        if (network != null) network!.close,
        if (database != null) database!.close,
        vault.clear,
        vault.close,
        if (directory != null) () => directory!.deleteSync(recursive: true),
        for (final listener in signals) listener.cancel,
      ]) {
        try {
          await release();
        } catch (_) {
          stdout.writeln('Cleanup failed');
          exitCode = 1;
        }
      }
    }
  }
}
