import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show AppLifecycleState, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:guidecast/playback_activity.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/playback_activity.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'home_fixture.dart' show loadHomeFonts;

final class _Viewing {
  final player = ScriptedPlayer();
  final frames = MpvDiagnostics();
  final activity = <bool>[];
  Object? failure;
  bool available = true;
  bool failRelease = false;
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
        return () {
          activity.add(false);
          if (failRelease) throw StateError('PRIVATE-MARKER');
        };
      },
    ),
  );

  Future<void> mount(WidgetTester tester, {required bool tv}) async {
    final db = session.database;
    final now = DateTime.utc(2027, 2, 5, 18);
    for (final kind in LibraryKind.values) {
      db.beginSection(kind)
        ..stage([ListingRow('1', 'Local fixture', guideId: 'station')])
        ..commit(success: now);
    }
    db.beginGuide(GuideSource.provider)
      ..stage([
        GuideStation('station'),
        GuideInterval(
          'station',
          now,
          now.add(const Duration(hours: 1)),
          'Programme',
        ),
      ])
      ..commit(now);
    await tester.pumpWidget(
      GcApp(
        tv: tv,
        home: SignedInLibrary(
          now: () => now,
          keepPlayingWhenHidden: true,
          video: (_) => const GcStatus(message: 'Synthetic picture'),
          openSession: () => session,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<int> open(MediaKind kind) => session.player.open(
    kind,
    (_) async => MediaSource(
      Uri.parse('https://fixture.invalid/video'),
      StreamFormat.mp4,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform Settings alone shows idle failures and clears recovered requests',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(960, 540)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final focus = tester.binding.handleAppLifecycleStateChanged;
        focus(AppLifecycleState.resumed);
        final view = _Viewing()..failure = IdleActivityFailure.linkage;
        final session = view.session;
        await view.mount(tester, tv: tv);
        final generation = await view.open(
          tv ? MediaKind.onDemand : MediaKind.live,
        );
        await tester.pump();
        view.frames.onFirstFrame!(generation);
        await tester.pumpAndSettle();
        final notice = find.textContaining(RegExp(r'AW10[0-3]'));
        expect(session.activityFailure, IdleActivityFailure.linkage);
        expect(notice, findsNothing);
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        void check(String code, String recovery) {
          expect(notice, findsOneWidget);
          expect(find.textContaining('($code)'), findsOneWidget);
          expect(find.textContaining(recovery), findsOneWidget);
          expect(find.bySemanticsLabel(RegExp(code)), findsOneWidget);
          expect(find.textContaining('MARKER'), findsNothing);
          expect(tester.takeException(), isNull);
        }

        check('AW101', 'Update Guidecast');
        if (Platform.isLinux) {
          await expectLater(
            find.byType(GcApp),
            matchesGoldenFile('goldens/${platform}_playback_activity.png'),
          );
        }
        Future<void> retry(Object? error) async {
          focus(AppLifecycleState.inactive);
          view.failure = error;
          focus(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
        }

        await retry(IdleActivityFailure.refused);
        check('AW102', 'Start playback again and keep Guidecast in focus');
        await retry(StateError('PRIVATE-MARKER'));
        check('AW100', 'Start playback again to retry');
        await retry(null);
        expect(session.activityFailure, isNull);
        expect(notice, findsNothing);
        view.failRelease = true;
        await retry(null);
        check('AW103', 'Quit and reopen');
        expect(view.player.commands, ['open']);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        final refresh = find.widgetWithText(GcButton, 'Refresh library');
        expect(tester.widget<GcButton>(refresh).focusNode?.hasFocus, isTrue);
        expect(refresh.hitTestable(), findsOneWidget);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
        expect(notice, findsNothing);
      },
    );
  }

  for (final error in [
    IdleActivityFailure.acquisition,
    IdleActivityFailure.refused,
  ]) {
    testWidgets(
      'Live TV ${error.code} clears after a new tune acquires the activity',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1024, 768);
        addTearDown(tester.view.reset);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final view = _Viewing()..failure = error;
        await view.session.vault.replace(
          ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
        );
        await view.mount(tester, tv: false);
        Future<void> tune() async {
          await tester.tap(find.text('Live TV').first);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Programme').first);
          await tester.pumpAndSettle();
        }

        Future<void> settings() async {
          await tester.tap(find.byTooltip('Settings'));
          await tester.pumpAndSettle();
        }

        await tune();
        view.frames.onFirstFrame!(1);
        await tester.pumpAndSettle();
        expect(view.session.activityFailure, error);
        expect(find.textContaining(error.code), findsNothing);
        await settings();
        expect(view.player.commands, ['open', 'stop']);
        expect(find.textContaining(error.code), findsOneWidget);
        expect(find.textContaining('Start playback again'), findsOneWidget);

        view.failure = null;
        await tune();
        expect(view.player.commands, ['open', 'stop', 'open']);
        view.frames.onFirstFrame!(1);
        expect(view.requests, 1);
        expect(view.session.activityFailure, error);
        view.frames.onFirstFrame!(2);
        expect(view.requests, 2);
        expect(view.session.activityFailure, isNull);
        await settings();
        expect(view.player.commands, ['open', 'stop', 'open', 'stop']);
        expect(view.activity, [true, false]);
        expect(find.textContaining(error.code), findsNothing);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
  }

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
    final errors = <IdleActivityFailure?>[];
    final close = beginFocusedPlayback(
      errors.add,
      acquire: () =>
          () => throw StateError('MARKER'),
    );
    close();
    close();
    expect(errors, [null, IdleActivityFailure.release]);
    expect(errors.last!.stage, IdleActivityStage.release);
    expect(errors.last!.code, 'AW103');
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
