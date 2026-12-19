import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show Size, FocusManager, AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:library_application/library_application.dart';
import 'package:library_data/library_data.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final class _ProgressDatabase implements LocalDatabase {
  Object? failure;
  bool active = true;
  @override
  late final progress = ProgressStore(
    read: (_) => null,
    allowed: (_) => true,
    persist: (_, _) {
      if (failure case final error?) throw error;
      return active;
    },
  );
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('unexpected database operation');
}

void main() {
  test(
    'final checkpoint retains only the last typed cause and clears it on retry',
    () {
      final db = _ProgressDatabase();
      final history = ManageHistory(
        StoredHistory(db),
        () => DateTime.utc(2026),
      );
      ViewingSession start() =>
          history.begin((listing: '1', episode: '2'), restart: false);
      for (final (failure, code) in [
        (DatabaseFailure.invalid, 'W601'),
        (DatabaseFailure.busy, 'W602'),
        (DatabaseFailure.closed, 'W603'),
        (DatabaseFailure.finished, 'W604'),
        (DatabaseFailure.storage, 'W605'),
        (DatabaseFailure.migration, 'W606'),
        (StateError('private-fixture'), 'W600'),
      ]) {
        db.failure = failure;
        final recorder = start()..finish(true);
        expect(recorder.checkpointFailure!.code, code);
        expect(episodeCheckpoint(recorder).code, code);
        expect(episodeCheckpoint(recorder).saved, isFalse);
      }
      for (final active in [true, false]) {
        db.failure = DatabaseFailure.busy;
        final recorder = start()
          ..observe(const Duration(seconds: 95), const Duration(seconds: 100));
        expect(recorder.checkpointFailure!.code, 'W602');
        db.failure = null;
        db.active = active;
        recorder.finish(true);
        expect(recorder.checkpointFailure, isNull);
        expect(episodeCheckpoint(recorder).saved, active);
        expect(episodeCheckpoint(recorder).code, active ? null : 'E101');
      }
    },
  );
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Future<ByteData> font(String name) => File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
    ).readAsBytes().then(ByteData.sublistView);
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    for (final scenario in [
      'automatic',
      'playNow',
      'cancel',
      'back',
      'failure',
      'stop',
      'background',
      'relock',
      'sharedRelock',
      'retryRelock',
      'playingRelock',
      'replaced',
      'writeDeclined',
      'missing',
      'renamed',
      'invalidId',
      'special',
      'unsupported',
    ]) {
      testWidgets('$platform episode progression $scenario', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final now = DateTime.utc(2026, 12, 17, 12);
        final db = MemoryDatabase();
        db.beginGuide(GuideSource.provider)
          ..stage([
            GuideStation('a', 'News'),
            GuideInterval(
              'a',
              now,
              now.add(const Duration(hours: 1)),
              'Bulletin',
            ),
          ])
          ..commit(now);
        final shared = scenario.endsWith('Relock');
        final restricted = LibraryKey(LibraryKind.series, 'p');
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([
              GroupRow('g', 'Group'),
              if (shared) GroupRow('p', 'Private'),
              ListingRow(
                '1',
                kind == LibraryKind.live ? 'News' : 'North Coast',
                groups: ['g', if (shared) 'p'],
                format: kind == LibraryKind.movies ? 'mp4' : null,
                guideId: kind == LibraryKind.live ? 'a' : null,
              ),
            ])
            ..commit(success: now);
        }
        if (shared) {
          db.setProtected(restricted, enabled: true);
          db.unlockGroup(restricted);
        }
        final rows = [
          EpisodeRow(
            scenario == 'invalidId' ? 'bonus' : '3',
            'Return',
            season: 2,
            number: 1,
            format: scenario == 'unsupported' ? 'avi' : 'mkv',
          ),
          EpisodeRow('1', 'Bonus', season: 0, number: 1, format: 'mp4'),
          EpisodeRow('2', 'Harbour', season: 1, number: 9, format: 'mp4'),
          EpisodeRow('4', 'Crossing', season: 2, number: 2, format: 'mp4'),
        ];
        db.cacheEpisodes('1', 'North Coast', rows);
        final history = ManageHistory(StoredHistory(db), () => now);
        bool watched(String id) =>
            history.read((listing: '1', episode: id)).watched;
        final store = FakeVaultStore(), account = VaultAccount.generate();
        final handle = store.open(account);
        await handle.replace(
          ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
        );
        handle.close();
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        final player = ScriptedPlayer();

        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              video: (_) => const GcStatus(message: 'Synthetic picture'),
              now: () => now,
              openSession: () => GuidecastSession(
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
        Future<void> tap(Finder target) async {
          await tester.tap(target.first);
          await tester.pumpAndSettle();
        }

        bool focused(String label) {
          final where = FocusManager.instance.primaryFocus?.context;
          return where != null &&
              find
                  .descendant(
                    of: find.byWidget(where.widget),
                    matching: find.text(label),
                  )
                  .evaluate()
                  .isNotEmpty;
        }

        Future<void> capture(String label) async {
          final folder = Platform.environment['GUIDECAST_EVIDENCE'];
          if (folder == null) return;
          final pending = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await pending;
            final data = await image.toByteData();
            image.dispose();
            await File('$folder/$platform-$label.rgba')
                .writeAsBytes(data!.buffer.asUint8List());
          });
        }

        Future<void> back() async {
          if (tv) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pumpAndSettle();
        }

        final events = <int>[];
        final savedBeforeOpen = <bool>[];
        final subscription = player.events.listen((event) {
          if (event is PhaseChanged && event.phase == PlaybackPhase.opening) {
            if (event.generation == 2) savedBeforeOpen.add(watched('2'));
            if (event.generation == 3) savedBeforeOpen.add(watched('3'));
            events.add(event.generation);
          }
        });
        addTearDown(subscription.cancel);
        final special = scenario == 'special';
        await tap(find.text('Series'));
        await tap(find.text('North Coast'));
        await tap(find.text(special ? 'Specials' : 'Season 1'));
        await tap(
          find.text(special ? 'Episode 1 · Bonus' : 'Episode 9 · Harbour'),
        );
        await tap(find.text('Play episode'));
        expect(events, [1]);
        expect(player.commands, ['open']);
        if (shared) {
          if (scenario == 'retryRelock') {
            player.interrupt(PlayerFailure.decode);
            await tester.pumpAndSettle();
            expect(find.text('Retry'), findsOneWidget);
          } else if (scenario == 'sharedRelock') {
            player.finish();
            await tester.pumpAndSettle();
            expect(focused('Play now'), isTrue);
          }
          db.relockGroups();
          // A protected title must disappear before the next countdown tick.
          await tester.pumpAndSettle();
          expect(player.commands, ['open', 'stop']);
          final private = RegExp(
            'North Coast|Harbour|Return|Play now|Retry|Synthetic picture',
          );
          expect(
            find.textContaining(private, skipOffstage: false),
            findsNothing,
          );
          expect(find.bySemanticsLabel(private), findsNothing);
          expect(focused('Back'), isTrue);
          if (scenario == 'sharedRelock') await capture('relocked');
          db.unlockGroup(restricted);
          await tester.pump(const Duration(seconds: 12));
          await tester.pumpAndSettle();
          expect(events, [1]);
          expect(find.text('Play now'), findsNothing);
          expect(find.text('Episode 9 · Harbour'), findsNothing);
          await back();
          expect(find.text('North Coast'), findsWidgets);
          return;
        }
        if (scenario == 'failure') {
          player.interrupt(PlayerFailure.decode);
        } else if (scenario == 'stop') {
          player.advance(
            const Duration(seconds: 95),
            duration: const Duration(seconds: 100),
          );
          await tester.pumpAndSettle();
          expect(watched('2'), isTrue);
          expect(find.text('Play now'), findsNothing);
          await back();
          if (player.commands.last != 'stop') await back();
        } else {
          if (scenario == 'writeDeclined') {
            history.mark((listing: '1', episode: '2'), watched: false);
          }
          if (scenario == 'missing' || scenario == 'renamed') {
            // First confirm the watched write. A later refresh can remove the
            // finished row or reuse its ID without invalidating that write.
            player.advance(
              const Duration(seconds: 95),
              duration: const Duration(seconds: 100),
            );
            await tester.pumpAndSettle();
            expect(watched('2'), isTrue);
            db.cacheEpisodes('1', 'North Coast', [
              if (scenario == 'renamed')
                EpisodeRow(
                  '2',
                  'private-fixture',
                  season: 1,
                  number: 9,
                  format: 'mp4',
                ),
              rows.first,
            ]);
          }
          player.finish();
        }
        await tester.pumpAndSettle();
        expect(player.commands, ['open', 'stop']);
        final unavailable = [
          'missing',
          'renamed',
          'invalidId',
        ].contains(scenario);
        if (unavailable ||
            scenario == 'stop' ||
            scenario == 'failure' ||
            special ||
            scenario == 'unsupported' ||
            scenario == 'writeDeclined') {
          if (scenario == 'writeDeclined')
            expect(find.textContaining('E101'), findsOneWidget);
          if (unavailable) {
            expect(find.textContaining('E102'), findsOneWidget);
            expect(find.textContaining('private-fixture'), findsNothing);
            expect(find.text('Series complete.'), findsNothing);
          }
          if (scenario == 'unsupported')
            expect(find.textContaining('E103'), findsOneWidget);
          if (special) expect(find.text('Episode complete.'), findsOneWidget);
          await tester.pump(const Duration(seconds: 12));
          expect(events, [1]);
          expect(find.text('Play now'), findsNothing);
          return;
        }
        expect(watched('2'), isTrue);
        expect(
          find.textContaining('Season 2 · Episode 1 · Return'),
          findsOneWidget,
        );
        expect(find.text('Playing in 10 seconds'), findsOneWidget);
        expect(focused('Play now'), isTrue);
        if (scenario == 'automatic') await capture('countdown');
        if (scenario == 'playNow') {
          await tester.sendKeyEvent(
            tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
          );
          await tester.pumpAndSettle();
        } else {
          if (scenario == 'cancel')
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump(const Duration(seconds: 9));
          await tester.pumpAndSettle();
          expect(find.text('Playing in 1 second'), findsOneWidget);
          expect(events, [1]);
          switch (scenario) {
            case 'back':
              await back();
            case 'cancel':
              expect(focused('Cancel'), isTrue);
              await capture('cancel');
              await tester.sendKeyEvent(
                tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
              );
            case 'background':
              tester.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.paused,
              );
              tester.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.resumed,
              );
            case 'relock':
              db.setProtected(
                LibraryKey(LibraryKind.series, 'g'),
                enabled: true,
              );
            case 'replaced':
              db.cacheEpisodes('1', 'North Coast', [rows[2], rows[3]]);
          }
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 1));
          await tester.pumpAndSettle();
          if (scenario != 'automatic') {
            expect(events, [1]);
            expect(find.text('Play now'), findsNothing);
            if (scenario == 'cancel' || scenario == 'back') {
              expect(find.text('Back to seasons'), findsOneWidget);
              expect(focused('Episode 9 · Harbour'), isTrue);
            }
            return;
          }
        }
        expect(events, [1, 2]);
        expect(player.commands, ['open', 'stop', 'open']);
        player.publish(const PhaseChanged(1, PlaybackPhase.ended));
        await tester.pump(const Duration(seconds: 11));
        expect(events, [1, 2]);
        expect(find.text('Play now'), findsNothing);
        player.finish();
        await tester.pumpAndSettle();
        expect(watched('3'), isTrue);
        expect(find.textContaining('Episode 2 · Crossing'), findsOneWidget);
        await tap(find.text('Play now'));
        expect(events, [1, 2, 3]);
        player.finish();
        await tester.pumpAndSettle();
        expect(watched('4'), isTrue);
        expect(savedBeforeOpen, [true, true]);
        expect(find.text('Series complete.'), findsOneWidget);
        expect(find.text('Play now'), findsNothing);
        if (scenario == 'automatic') await capture('finished');
        await back();
        expect(find.text('Season 2'), findsOneWidget);
        expect(focused('Episode 2 · Crossing'), isTrue);
        await tester.pump(const Duration(seconds: 12));
        expect(events, [1, 2, 3]);
      });
    }
  }
}
