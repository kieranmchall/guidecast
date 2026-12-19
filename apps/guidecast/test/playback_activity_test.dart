import 'dart:async';

import 'package:database_testing/database_testing.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/playback_activity.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/playback_activity.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final class _Viewing {
  final player = ScriptedPlayer();
  final frames = MpvDiagnostics();
  final activity = <bool>[];
  Object? failure;
  bool available = true;
  int requests = 0;
  late final session = GuidecastSession(
    OriginPolicy(),
    account: VaultAccount.generate(),
    databasePath: 'unused',
    openDatabase: (_) => MemoryDatabase(),
    openVault: FakeVaultStore().open,
    connect: (policy) => ScopedNetworkClient(
      FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
      policy,
      NetworkLimits(maxRetries: 0),
    ),
    createPlayer: (_) => player,
    diagnostics: frames,
    beginFocusedPlayback: (report) => beginFocusedPlayback(
      report,
      acquire: () {
        requests++;
        if (failure case final error?) throw error;
        if (!available) return null;
        activity.add(true);
        return () => activity.add(false);
      },
    ),
  );

  Future<int> open(MediaKind kind) => session.player.open(
    kind,
    (_) async => MediaSource(
      Uri.parse('https://fixture.invalid/video'),
      StreamFormat.mp4,
    ),
  );
}

void main() {
  testWidgets('private failure codes retain the stage without native text', (
    tester,
  ) async {
    final focus = tester.binding.handleAppLifecycleStateChanged;
    final view = _Viewing();
    addTearDown(view.session.close);
    focus(AppLifecycleState.resumed);
    final id = await view.open(MediaKind.onDemand);
    await tester.pump();
    view.frames.onFirstFrame!(id);
    expect(view.session.activityFailure, isNull);
    for (final (error, stage, code) in [
      (IdleActivityFailure.linkage, IdleActivityStage.link, 'AW101'),
      (IdleActivityFailure.refused, IdleActivityStage.acquire, 'AW102'),
      (StateError('MARKER'), IdleActivityStage.acquire, 'AW100'),
    ]) {
      focus(AppLifecycleState.inactive);
      view.failure = error;
      focus(AppLifecycleState.resumed);
      final failure = view.session.activityFailure!;
      expect(failure.stage, stage);
      expect(failure.code, code);
      expect(failure.toString(), isNot(contains('MARKER')));
      expect(view.player.commands, ['open']);
    }
    final errors = <IdleActivityFailure>[];
    final close = beginFocusedPlayback(
      errors.add,
      acquire: () =>
          () => throw StateError('MARKER'),
    );
    close();
    close();
    expect(errors.single.stage, IdleActivityStage.release);
    expect(errors.single.code, 'AW103');
  });

  for (final kind in MediaKind.values) {
    testWidgets('$kind requires focused, playing video across layout changes', (
      tester,
    ) async {
      final view = _Viewing();
      addTearDown(view.session.close);
      final focus = tester.binding.handleAppLifecycleStateChanged;
      focus(AppLifecycleState.resumed);
      final id = await view.open(kind);
      await tester.pump();
      // A playback clock and format metadata do not establish a picture.
      view.player.advance(const Duration(seconds: 1));
      await tester.pump();
      expect(view.activity, isEmpty);
      view.frames.onFirstFrame!(id);
      view.frames.onFirstFrame!(id);
      // Layout changes neither replace the active tune nor acquire again.
      tester.view.physicalSize = tester.view.physicalSize * 2;
      addTearDown(tester.view.reset);
      await tester.pump();
      expect(view.activity, [true]);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.detached,
      ]) {
        focus(state);
        expect(view.activity.removeLast(), isFalse);
        expect(view.activity, [true]);
        focus(AppLifecycleState.resumed);
        expect(view.activity.removeLast(), isTrue);
        expect(view.activity, [true]);
      }
      expect(view.player.commands, ['open']);
      view.player.pause(true);
      await tester.pump();
      focus(AppLifecycleState.inactive);
      view.player.pause(false);
      await tester.pump();
      expect(view.activity, [true, false]);
      focus(AppLifecycleState.resumed);
      view.player.stall();
      await tester.pump();
      expect(view.activity, [true, false, true, false]);
      view.player.pause(false);
      await tester.pump();
      view.player.finish();
      await tester.pump();
      view.frames.onFirstFrame!(id);
      expect(view.activity, [true, false, true, false, true, false]);
    });
  }

  testWidgets(
    'replacement, failure and stop revoke only their own generation',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final view = _Viewing();
      addTearDown(view.session.close);
      final live = await view.open(MediaKind.live);
      await tester.pump();
      view.frames.onFirstFrame!(live);
      final movie = await view.open(MediaKind.onDemand);
      await tester.pump();
      view.frames.onFirstFrame!(live);
      expect(view.activity, [true, false]);
      view.frames.onFirstFrame!(movie);
      view.player.interrupt(PlayerFailure.decode);
      await tester.pump();
      view.frames.onFirstFrame!(movie);
      expect(view.activity, [true, false, true, false]);
      final episode = await view.open(MediaKind.onDemand);
      await tester.pump();
      view.frames.onFirstFrame!(episode);
      view.player.stop();
      await tester.pump();
      expect(view.activity, [true, false, true, false, true, false]);
    },
  );

  testWidgets(
    'a picture before playing waits, and close seals delayed events',
    (tester) async {
      final view = _Viewing();
      addTearDown(view.session.close);
      final focus = tester.binding.handleAppLifecycleStateChanged;
      focus(AppLifecycleState.resumed);
      final source = Completer<MediaSource>();
      final opening = view.session.player.open(
        MediaKind.onDemand,
        (_) => source.future,
      );
      await tester.pump();
      final picture = view.frames.onFirstFrame!;
      picture(1);
      expect(view.activity, isEmpty);
      source.complete(
        MediaSource(
          Uri.parse('https://fixture.invalid/video'),
          StreamFormat.mp4,
        ),
      );
      await opening;
      await tester.pump();
      expect(view.activity, [true]);
      view.session.close();
      expect(view.activity, [true, false]);
      picture(1);
      focus(AppLifecycleState.inactive);
      focus(AppLifecycleState.resumed);
      await tester.pump();
      expect(view.activity, [true, false]);
    },
  );

  testWidgets(
    'unavailable activity is optional and player disposal releases it',
    (tester) async {
      final view = _Viewing()..available = false;
      addTearDown(view.session.close);
      final focus = tester.binding.handleAppLifecycleStateChanged;
      focus(AppLifecycleState.resumed);
      final id = await view.open(MediaKind.live);
      await tester.pump();
      view.frames.onFirstFrame!(id);
      expect(view.requests, 1);
      expect(view.activity, isEmpty);
      view.available = true;
      focus(AppLifecycleState.inactive);
      focus(AppLifecycleState.resumed);
      expect(view.activity, [true]);
      view.player.dispose();
      await tester.pump();
      expect(view.activity, [true, false]);
      expect(view.frames.onFirstFrame, isNull);
    },
  );
}
