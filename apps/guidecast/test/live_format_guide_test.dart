import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_presentation/playback_presentation.dart';
import 'package:player_core/player_core.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

/// Only the native decoder is scripted. Requests still go through the signed-in
/// library, guide, live session, access checks and production source resolver.
final class _Player extends SessionPlayer {
  final calls = <String>[];
  Tune? active;
  bool edge = false;

  @override
  void load(Tune tune, MediaSource source) {
    expect(active, isNull, reason: 'Release the previous tune before opening');
    expect(tune.kind, MediaKind.live);
    active = tune;
    edge = source.liveEdge;
    calls.add(source.format.name);
  }

  void reject(PlayerFailure failure, {UnsupportedMedia? detail}) =>
      this.fail(active!, failure, unsupported: detail);
  void play() =>
      publish(PhaseChanged(active!.generation, PlaybackPhase.playing));

  @override
  void release() {
    if (active != null) calls.add('release');
    active = null;
  }

  @override
  void setPaused(bool paused) => failUnexpected();
  @override
  void setPosition(Duration position) => failUnexpected();
  @override
  void setTrack(TrackKind kind, int? id) => failUnexpected();
  Never failUnexpected() => throw StateError('Unexpected player command');
}

Future<ByteData> _font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader('Roboto')
          ..addFont(_font('Roboto-Regular.ttf'))
          ..addFont(_font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(_font('MaterialIcons-Regular.otf'))).load();
  });
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';

    for (final scenario in [
      'hls',
      'rotation',
      'fallback',
      'bothIncompatible',
      'unknownFormats',
      'unknownFeature',
      'emptyInput',
      'playerError',
      'startupTimeout',
      'earlyEnd',
      'refusalAfterSwitch',
      'refused',
      'authentication',
      'redirectBlocked',
      'providerLimit',
      // Additional checks on an integration containing the current-slot
      // activation and preview ownership changes from #120 and #123.
      if (Platform.environment['GUIDECAST_TEST_LIVE_PAIR'] == '1') ...[
        'directClick',
        'directClickFallback',
      ],
    ]) {
      testWidgets('$platform live guide $scenario', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final now = DateTime.utc(2026, 12, 17, 19, 40);
        final db = MemoryDatabase();
        db.beginGuide(GuideSource.provider)
          ..stage([
            for (final name in ['Harbour', 'Coast']) ...[
              GuideStation(name),
              GuideInterval(
                name,
                now.subtract(const Duration(minutes: 40)),
                now.add(const Duration(minutes: 20)),
                '$name news',
              ),
              GuideInterval(
                name,
                now.add(const Duration(minutes: 20)),
                now.add(const Duration(minutes: 80)),
                '$name later',
              ),
            ],
          ])
          ..commit(now);
        db.beginSection(LibraryKind.live)
          ..stage([
            GroupRow('g', 'News'),
            ListingRow('1', 'Harbour TV', groups: ['g'], guideId: 'Harbour'),
            ListingRow('2', 'Coast TV', groups: ['g'], guideId: 'Coast'),
          ])
          ..commit(success: now);
        for (final kind in [LibraryKind.movies, LibraryKind.series]) {
          db.beginSection(kind).commit(success: now);
        }
        final store = FakeVaultStore(), account = VaultAccount.generate();
        final handle = store.open(account);
        await handle.replace(
          ProviderCredentials(
            'https://provider.invalid',
            'synthetic',
            'fixture',
          ),
        );
        handle.close();
        final player = _Player();
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        late GuidecastSession session;
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              now: () => now,
              video: (_) => const GcStatus(message: 'Synthetic picture'),
              openSession: () => session = GuidecastSession(
                OriginPolicy(),
                account: account,
                databasePath: 'unused',
                openDatabase: (_) => db,
                openVault: store.open,
                createPlayer: (_) => player,
                connect: (policy) => ScopedNetworkClient(
                  network,
                  policy,
                  NetworkLimits(maxRetries: 0),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String label) async {
          await tester.tap(find.text(label).first);
          await tester.pumpAndSettle();
        }

        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> back() async {
          if (tv) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pumpAndSettle();
        }

        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        final startup = switch (scenario) {
          'unknownFeature' => (null, 'T100', 'could not start'),
          'emptyInput' => (
            UnsupportedCause.emptyInput,
            'T122',
            'received no media data',
          ),
          'playerError' => (
            UnsupportedCause.playerError,
            'T123',
            'player reported a startup error',
          ),
          'startupTimeout' => (
            UnsupportedCause.startupTimeout,
            'T124',
            'timed out before playback',
          ),
          'earlyEnd' => (
            UnsupportedCause.earlyEnd,
            'T125',
            'ended before playback began',
          ),
          _ => null,
        };

        Future<Uint8List?> capture(String stage) async {
          if (scenario != 'rotation' &&
              !scenario.startsWith('directClick') &&
              scenario != 'bothIncompatible' &&
              startup == null) {
            return null;
          }
          final pending = captureImage(tester.element(find.byType(GcApp)));
          return tester.runAsync(() async {
            final image = await pending;
            final data = await image.toByteData();
            image.dispose();
            final bytes = data!.buffer.asUint8List();
            final folder = Platform.environment['GUIDECAST_EVIDENCE'];
            if (folder != null) {
              await File('$folder/$platform-$scenario-$stage.rgba')
                  .writeAsBytes(bytes);
            }
            return bytes;
          });
        }

        final overlay = find.byType(PlaybackOverlay);
        final switched =
            scenario.startsWith('directClick') || scenario == 'rotation';
        final fallback =
            startup != null ||
            scenario == 'fallback' ||
            scenario == 'bothIncompatible' ||
            scenario == 'unknownFormats' ||
            scenario == 'refusalAfterSwitch' ||
            scenario == 'directClickFallback';
        await tap('Live TV');
        await tap('Harbour news');
        expect(player.calls, ['hls']);
        expect(session.playback.channelId, '1');
        if (switched) {
          player.play();
          await tester.pumpAndSettle();
          await tap('Coast news');
          expect(player.calls, ['hls', 'release', 'hls']);
          expect(session.playback.channelId, '2');
          expect(overlay, findsNothing);
        }
        final before = [...player.calls];
        if (fallback) {
          player.reject(
            PlayerFailure.unsupported,
            detail: scenario == 'unknownFormats'
                ? null
                : UnsupportedMedia(
                    StreamFormat.hls,
                    UnsupportedOperation.open,
                    startup == null
                        ? UnsupportedCause.masterPlaylist
                        : UnsupportedCause.unknownFeature,
                  ),
          );
          await tester.pump();
          expect(player.active, isNull);
          expect(player.calls, [...before, 'release']);
          await tester.pump(const Duration(seconds: 1));
          await tester.pumpAndSettle();
          expect(player.calls, [...before, 'release', 'transportStream']);
        }
        final incompatible =
            startup != null ||
            scenario == 'bothIncompatible' ||
            scenario == 'unknownFormats';
        if (incompatible ||
            scenario == 'refusalAfterSwitch' ||
            !fallback && !switched && scenario != 'hls') {
          final opened = [...player.calls];
          player.reject(
            startup != null
                ? PlayerFailure.decode
                : incompatible
                ? PlayerFailure.unsupported
                : scenario == 'refusalAfterSwitch'
                ? PlayerFailure.refused
                : PlayerFailure.values.byName(scenario),
            detail: startup?.$1 != null
                ? UnsupportedMedia(
                    StreamFormat.transportStream,
                    UnsupportedOperation.open,
                    startup!.$1!,
                  )
                : scenario == 'bothIncompatible'
                ? const UnsupportedMedia(
                    StreamFormat.transportStream,
                    UnsupportedOperation.open,
                    UnsupportedCause.mediaType,
                  )
                : null,
          );
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 12));
          expect(player.active, isNull);
          expect(player.calls, [...opened, 'release']);
          if (scenario == 'bothIncompatible') {
            expect(find.textContaining('H103'), findsOneWidget);
            expect(find.textContaining('T102'), findsOneWidget);
            expect(find.textContaining('playlist'), findsOneWidget);
            expect(find.textContaining('Try another channel'), findsOneWidget);
            expect(find.text('Retry'), findsOneWidget);
            await capture('failure');
            await tap('Retry');
            expect(player.calls, [...opened, 'release', 'hls']);
            player.play();
            await tester.pumpAndSettle();
          }
          if (startup != null) {
            expect(
              find.textContaining('unsupported playlist feature (H119)'),
              findsOneWidget,
            );
            expect(
              find.textContaining('MPEG-TS ${startup.$3} (${startup.$2})'),
              findsOneWidget,
            );
            expect(find.textContaining('Try another channel'), findsOneWidget);
            expect(find.text('Retry'), findsOneWidget);
            await capture('failure');
            await back();
            expect(overlay, findsNothing);
            await tap('Coast news');
            expect(player.calls, [...opened, 'release', 'hls']);
            player.play();
            await tester.pumpAndSettle();
            expect(session.playback.channelId, '2');
            expect(find.textContaining('H119'), findsNothing);
            expect(find.textContaining(startup.$2), findsNothing);
          }
          if (scenario == 'unknownFormats') {
            expect(find.textContaining('H100'), findsOneWidget);
            expect(find.textContaining('T100'), findsOneWidget);
            expect(find.text('Retry'), findsOneWidget);
          }
          if (!incompatible) {
            expect(find.text('Retry'), findsNothing);
            if (scenario == 'refusalAfterSwitch') {
              expect(find.textContaining('Stream refused'), findsOneWidget);
            }
          }
          expect(find.textContaining('H103'), findsNothing);
          expect(find.textContaining('T102'), findsNothing);
          return;
        }
        final last = player.active!;
        player.play();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        final expected = [
          ...before,
          if (fallback) ...['release', 'transportStream'],
        ];
        expect(player.calls, expected);
        expect(overlay, findsNothing);
        expect(find.textContaining('H103'), findsNothing);
        final label = switched ? 'Coast news' : 'Harbour news';
        if (scenario == 'rotation') {
          final selection = session.playback.selection;
          void rotate() => player.fail(
            player.active!,
            PlayerFailure.redirectBlocked,
            liveRefresh: LiveRefreshFailure.providerHostChanged,
          );
          for (final delay in [1, 2]) {
            final view = delay == 1 ? findsNothing : findsOneWidget;
            final before = [...player.calls];
            rotate();
            await tester.pumpAndSettle();
            expect(overlay, view);
            expect(find.text('Reconnecting…'), findsOneWidget);
            expect(player.calls, [...before, 'release']);
            await tester.pump(Duration(seconds: delay));
            await tester.pumpAndSettle();
            expect(player.calls, [...before, 'release', 'hls']);
            expect(player.edge, isTrue);
            player.play();
            await tester.pumpAndSettle();
            expect(overlay, view);
            expect(session.playback.selection, same(selection));
            expect(session.playback.channelId, '2');
            expect(find.text('Synthetic picture'), findsOneWidget);
            expect(find.textContaining('H226'), findsNothing);
            await capture(delay == 1 ? 'preview' : 'playing');
            if (delay == 1) {
              expect(
                tester
                    .widget<GcTimeline>(find.byType(GcTimeline))
                    .focusNode
                    .hasPrimaryFocus,
                isTrue,
              );
              await tap(label);
            }
          }
          rotate();
          await tester.pumpAndSettle();
          expect(find.textContaining('changed media servers'), findsOneWidget);
          expect(find.textContaining('H226'), findsOneWidget);
          expect(find.textContaining('synthetic'), findsNothing);
          expect(find.textContaining('fixture'), findsNothing);
          expect(find.textContaining('provider.invalid'), findsNothing);
          expect(find.text('Retry'), findsOneWidget);
          expect(find.text('Channel up'), findsOneWidget);
          expect(find.text('Previous channel'), findsOneWidget);
          await capture('failure');
          await key(choose);
          expect(player.active, isNotNull);
          expect(session.playback.channelId, '2');
          player.play();
          await tester.pumpAndSettle();
          expect(find.textContaining('H226'), findsNothing);
          for (final (cause, code, reason) in [
            (InputCause.invalidRedirect, 'N1305', 'invalid stream address'),
            (InputCause.onward, 'N1318', 'redirected to another server'),
            (null, 'H127', 'blocked a new stream redirect'),
          ]) {
            rotate();
            await tester.pump();
            await tester.pump(const Duration(seconds: 1));
            await tester.pumpAndSettle();
            expect(player.edge, isTrue);
            player.fail(
              player.active!,
              PlayerFailure.redirectBlocked,
              inputProblem: cause == null
                  ? null
                  : (
                      operation: InputOperation.open,
                      stage: InputStage.response,
                      cause: cause,
                    ),
            );
            await tester.pumpAndSettle();
            expect(find.textContaining(reason), findsOneWidget);
            expect(find.textContaining(code), findsOneWidget);
            expect(find.textContaining('H226'), findsNothing);
            expect(find.textContaining('provider.invalid'), findsNothing);
            expect(find.text('Retry'), findsOneWidget);
            expect(find.text('Channel up'), findsOneWidget);
            expect(find.text('Previous channel'), findsOneWidget);
            await capture(code);
            await key(choose);
            expect(player.edge, isTrue);
            expect(session.playback.channelId, '2');
            player.play();
            await tester.pumpAndSettle();
            expect(find.textContaining(code), findsNothing);
          }
          await key(choose);
          await tap('Previous channel');
          expect(session.playback.channelId, '1');
          return;
        }
        final preview = await capture('preview');
        await tap(label);
        expect(overlay, findsOneWidget);
        await key(choose);
        expect(find.text('Exit playback'), findsOneWidget);
        await capture('controls');
        await back();
        expect(overlay, findsOneWidget);
        await back();
        expect(overlay, findsNothing);
        expect(
          tester
              .widget<GcTimeline>(find.byType(GcTimeline))
              .focusNode
              .hasPrimaryFocus,
          isTrue,
        );
        expect(session.playback.channelId, switched ? '2' : '1');
        if (switched) {
          final returned = await capture('returned');
          expect(returned!.length, preview!.length);
          // Keep the pixel buffer out of failure messages.
          expect(
            Iterable<int>.generate(preview.length)
                .every((i) => preview[i] == returned[i]),
            isTrue,
          );
        }
        expect(player.active, same(last));
        expect(player.calls, expected);
      });
    }
  }
}
