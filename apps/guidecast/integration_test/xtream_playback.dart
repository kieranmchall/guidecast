import 'dart:async';
import 'dart:io';

import 'package:account_data/account_data.dart';
import 'package:account_domain/account_domain.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

/// Private smoke test, independent of the metadata check. The scheduler
/// serialises jobs. A second process on the same host must also take this lock.
Future<void> main(List<String> args) async {
  final env = Platform.environment;
  if (args.isNotEmpty ||
      env.containsKey('CI') ||
      env.containsKey('GITHUB_ACTIONS')) {
    stdout.writeln('Playback not run (refused)');
    exitCode = 64;
    return;
  }
  final address = env['XTREAM_BASE_URL'];
  final user = env['XTREAM_USERNAME'];
  final password = env['XTREAM_PASSWORD'];
  if (address == null ||
      user == null ||
      password == null ||
      [address, user, password].any((value) => value.trim().isEmpty)) {
    stdout.writeln('Playback not run (configuration)');
    exitCode = 77;
    return;
  }
  var outcome = 'failed (setup)';
  RandomAccessFile? lock;
  try {
    final login = Login(address, user, password).validate();
    final home = env['HOME'];
    if (home == null || home.isEmpty) throw StateError('No private home');
    lock = File('$home/.guidecast-playback.lock')
        .openSync(mode: FileMode.append);
    try {
      lock.lockSync(FileLock.exclusive);
    } on FileSystemException {
      outcome = 'not run (busy)';
      return;
    }
    outcome = await _smoke(login);
  } catch (_) {
    outcome = 'failed (setup)';
  } finally {
    try {
      lock?.closeSync();
    } catch (_) {
      outcome = 'failed (cleanup)';
    }
    exitCode = outcome == 'passed'
        ? 0
        : outcome.startsWith('not run')
        ? 77
        : 1;
    stdout.writeln('Playback $outcome');
  }
}

Future<String> _smoke(ProviderLogin login) async {
  final vault = FakeVaultStore().open(VaultAccount.generate());
  final db = MemoryDatabase();
  NetworkClient connect(OriginPolicy policy) => createNetworkClient(
    policy,
    limits: NetworkLimits(maxRetries: 0, maxRedirects: 0),
  );
  final account = XtreamAccounts(vault, connect, now: DateTime.now);
  NetworkClient? network;
  XtreamCatalogue? catalogue;
  PlayerEngine? player;
  XtreamLive? transport;
  var stopped = false;
  void cancel([ProcessSignal? signal]) {
    stopped = true;
    account.cancel();
    catalogue?.cancel();
    transport?.stop();
  }

  final signals = <StreamSubscription<ProcessSignal>>[];
  try {
    for (final signal in [
      ProcessSignal.sigint,
      if (!Platform.isWindows) ProcessSignal.sigterm,
    ]) {
      signals.add(signal.watch().listen(cancel));
    }
    await account.authenticate(login, approvedOrigin: login.insecureOrigin);
    if (stopped) return 'cancelled';
    if (account.connectionInUse != false || !account.reportedConnections) {
      return 'not run (busy or unknown)';
    }
    final policy = account.activePolicy;
    network = connect(policy);
    catalogue = XtreamCatalogue(db, network, vault);
    await catalogue.importSection(Shelf.live).drain<void>();
    if (stopped) return 'cancelled';
    final items = catalogue.read(Shelf.live, 0, 1).items;
    if (items.isEmpty) return 'not run (empty)';
    final diagnostics = MpvDiagnostics();
    player = createMpvPlayer(
      policy,
      silent: true,
      diagnostics: diagnostics,
      // Inherit the trusted Cloud route used for metadata. Never attempt a
      // direct fallback when the managed proxy denies a request.
      useEnvironmentProxy: true,
    );
    transport = XtreamLive(player, vault, policy, db);
    // One direct stream with no fallback, reconnect, second tune or capture.
    final observation = Completer<String>();
    void finish(String result) {
      if (!observation.isCompleted) observation.complete(result);
    }

    Duration? initial;
    final position = player.events.listen((event) {
      if (event is! PositionChanged) return;
      initial ??= event.position;
      if (event.position - initial! >= const Duration(seconds: 2)) {
        finish('passed');
      }
    });
    final state = transport
        .start(
          LiveChannel(items.single.id.providerId),
          LiveFormat.transportStream,
        )
        .listen((event) {
          switch (event) {
            case LiveEvent.playing || LiveEvent.buffering:
              break;
            case LiveEvent.providerHostChanged ||
                LiveEvent.redirectBlocked ||
                LiveEvent.providerLimit ||
                LiveEvent.blocked:
              final reason = switch (diagnostics.refusal) {
                MediaRefusal.tls => 'TLS',
                MediaRefusal.missingRedirect => 'missing redirect',
                MediaRefusal.emptyRedirect => 'empty redirect',
                MediaRefusal.invalidRedirect => 'invalid redirect',
                MediaRefusal.crossOrigin => 'cross-origin redirect',
                MediaRefusal.sameOriginPolicy => 'same-origin redirect policy',
                MediaRefusal.redirectLimit => 'redirect limit',
                MediaRefusal.backoff => 'backoff',
                MediaRefusal.rateLimit => 'rate limit',
                MediaRefusal.restricted => 'restricted',
                MediaRefusal.localPolicy || null => 'local policy',
              };
              finish('not run (refused $reason)');
            case LiveEvent.rejected:
              finish('failed (rejected)');
            case LiveEvent.interrupted:
              // A live feed ending normally also interrupts the session.
              finish(switch (diagnostics.failureStage) {
                MediaStage.connection => 'failed (connection)',
                MediaStage.headers => 'failed (headers)',
                MediaStage.response => 'failed (response)',
                MediaStage.stream => 'failed (stream)',
                null => 'failed (ended)',
              });
            case LiveEvent.incompatible:
              finish('failed (format)');
            case LiveEvent.failed:
              finish('failed (player)');
          }
        }, onDone: () => finish('cancelled'));
    try {
      return await observation.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () => 'failed (timeout)',
      );
    } finally {
      transport.stop();
      await state.cancel();
      await position.cancel();
    }
  } on ImportFailure catch (error) {
    if (stopped) return 'cancelled';
    return error == ImportFailure.denied
        ? 'failed (rejected)'
        : 'not run (catalogue)';
  } on SignInFailure catch (error) {
    if (stopped) return 'cancelled';
    return error == SignInFailure.rejected
        ? 'failed (rejected)'
        : 'not run (authentication)';
  } finally {
    cancel();
    player?.dispose();
    network?.close();
    db.close();
    await vault.clear();
    vault.close();
    for (final subscription in signals) {
      await subscription.cancel();
    }
  }
}
