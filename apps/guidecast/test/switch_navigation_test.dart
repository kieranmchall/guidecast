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
import 'package:playback_application/playback_application.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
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
    for (final episode in [false, true]) {
      final next = episode ? 'Series' : 'Movies';
      testWidgets('dispose live preview on navigation to $next, tv=$tv', (
        tester,
      ) async {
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
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([
              GroupRow('g', 'Group'),
              ListingRow(
                '1',
                kind == LibraryKind.live ? 'News' : 'Item',
                groups: ['g'],
                format: kind == LibraryKind.movies ? 'mp4' : null,
                guideId: kind == LibraryKind.live ? 'a' : null,
              ),
            ])
            ..commit(success: now);
        }
        db.cacheMovie('1', 'Item', TitleExtras(summary: 'Summary'));
        db.cacheEpisodes('1', 'Item', [
          EpisodeRow('2', 'Part', season: 1, number: 1, format: 'mkv'),
        ]);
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
        late GuidecastSession session;
        var language = 'es';
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              video: (_) => const GcStatus(message: 'Synthetic picture'),
              now: () => now,
              deviceLanguage: () => language,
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
        Future<void> tap(Finder target) async {
          await tester.tap(target.first);
          await tester.pumpAndSettle();
        }

        await tap(find.text('Live TV'));
        await tap(find.text('Bulletin'));
        expect(session.playback.status, LiveStatus.playing);
        expect(player.commands, ['open']);
        await tap(find.byTooltip(next));
        expect(session.playback.status, LiveStatus.idle);
        expect(player.commands, ['open', 'stop']);
        await tap(find.text('Item'));
        if (episode) {
          await tap(find.text('Season 1'));
          await tap(find.text('Episode 1 · Part'));
        }
        await tap(find.text(episode ? 'Play episode' : 'Play'));
        expect(player.commands, ['open', 'stop', 'open']);
        // A callback arriving from the disposed live page cannot tear down
        // or replace the new title, even after the old route is gone.
        player.publish(const PlaybackFailed(1, PlayerFailure.transport));
        player.publish(const PhaseChanged(1, PlaybackPhase.ended));
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(session.playback.status, LiveStatus.idle);
        expect(player.commands, ['open', 'stop', 'open']);
        expect(find.text('Synthetic picture'), findsOneWidget);

        // A stale preview must not own the new movie or episode's search.
        // Even with the service unavailable the host prefills the current
        // device language when opening the form, not at session startup.
        language = 'it';
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        await tap(find.text('Audio and subtitles'));
        await tap(find.text('Search OpenSubtitles'));
        expect(find.textContaining('(OS601)').hitTestable(), findsOneWidget);
        final fields = {
          for (final field in tester.widgetList<GcTextField>(
            find.byType(GcTextField),
          ))
            field.label: field.initialValue,
        };
        expect(fields['Language code'], 'it');
        expect(fields[episode ? 'Series title' : 'Movie title'], 'Item');
        if (episode) {
          expect(fields['Season'], '1');
          expect(fields['Episode'], '1');
          expect(fields['Episode title'], 'Part');
        }
        expect(player.commands, ['open', 'stop', 'open']);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
        expect(player.commands, ['open', 'stop', 'open', 'stop']);
        expect(network.closed, isTrue);
      });
    }
  }
}
