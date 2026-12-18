import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'visibility_trace.dart';

enum _Case { focus, hidden, paused, detached, relock, expiry, stop, shutdown }

void main() {
  testWidgets('trace caps event volume', (tester) async {
    await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Ready')));
    final player = ScriptedPlayer();
    addTearDown(player.dispose);
    final trace = VisibilityTrace(player);
    addTearDown(trace.close);
    for (var i = 0; i < 64; i++) {
      trace.didChangeAppLifecycleState(AppLifecycleState.inactive);
    }
    final snapshot = trace.records;
    expect(snapshot, hasLength(64));
    expect(trace.truncated, isFalse);
    trace.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(trace.records, snapshot);
    expect(trace.truncated, isTrue);
  });

  for (final kind in LibraryKind.values) {
    for (final scenario in _Case.values) {
      testWidgets('${kind.name} lifecycle ${scenario.name}', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.reset);
        var now = DateTime.utc(2026, 12, 17, 12);
        final db = MemoryDatabase();
        for (final section in LibraryKind.values) {
          db.beginSection(section)
            ..stage([
              GroupRow('g', 'Sample'),
              ListingRow(
                '1',
                'Fixture',
                groups: ['g'],
                guideId: 'a',
                format: section == LibraryKind.movies ? 'mp4' : null,
              ),
            ])
            ..commit(success: now);
        }
        db.beginGuide(GuideSource.provider)
          ..stage([
            GuideStation('a'),
            GuideInterval(
              'a',
              now,
              now.add(const Duration(hours: 1)),
              'Bulletin',
            ),
          ])
          ..commit(now);
        db.cacheMovie('1', 'Fixture', TitleExtras(summary: 'Synthetic film'));
        db.cacheEpisodes('1', 'Fixture', [
          EpisodeRow('2', 'Pilot', season: 1, number: 1, format: 'mkv'),
        ]);
        final group = LibraryKey(kind, 'g');
        if (scenario == _Case.expiry || scenario == _Case.relock) {
          db.setProtected(group, enabled: true);
          db.unlockGroup(group);
        }
        final account = VaultAccount.generate();
        final vault = FakeVaultStore();
        final handle = vault.open(account);
        await handle.replace(
          ProviderCredentials(
            'https://provider.invalid',
            'synthetic',
            'fixture',
          ),
        );
        handle.close();
        late GuidecastSession session;
        final player = ScriptedPlayer();
        final trace = VisibilityTrace(player);
        addTearDown(trace.close);
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        await tester.pumpWidget(
          GcApp(
            tv: false,
            home: SignedInLibrary(
              video: (_) => const GcStatus(message: 'Synthetic picture'),
              now: () => now,
              openSession: () => session = GuidecastSession(
                OriginPolicy(),
                account: account,
                databasePath: 'unused',
                openDatabase: (_) => db,
                openVault: vault.open,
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

        switch (kind) {
          case LibraryKind.live:
            await tap('Live TV');
            await tap('Bulletin');
          case LibraryKind.movies:
            await tap('Movies');
            await tap('Fixture');
            await tap('Play');
          case LibraryKind.series:
            await tap('Series');
            await tap('Fixture');
            await tap('Season 1');
            await tap('Episode 1 · Pilot');
            await tap('Play episode');
        }
        Iterable<String> events() => trace.records.map((r) => r.event);
        expect(events(), ['player.opening', 'player.playing']);
        Future<void> transition(AppLifecycleState state) async {
          tester.binding.handleAppLifecycleStateChanged(state);
          await tester.pump();
        }

        Future<void> shutdown() async {
          await tester.pumpWidget(
            const GcApp(home: GcStatus(message: 'Closed')),
          );
          await tester.pumpAndSettle();
        }

        if (scenario == _Case.focus) {
          for (var cycle = 0; cycle < 2; cycle++) {
            if (cycle == 1 && kind != LibraryKind.live) player.pause(true);
            await tester.pump();
            final before = events()
                .where((e) => e.startsWith('player.'))
                .toList();
            await transition(AppLifecycleState.inactive);
            tester.view.physicalSize = const Size(1440, 900);
            await tester.pump(const Duration(seconds: 2));
            tester.view.physicalSize = const Size(1280, 720);
            await transition(AppLifecycleState.resumed);
            await tester.pumpAndSettle();
            expect(events().where((e) => e.startsWith('player.')), before);
            expect(player.commands, ['open']);
          }
          expect(events().where((e) => e.startsWith('app.')), [
            'app.inactive',
            'app.resumed',
            'app.inactive',
            'app.resumed',
          ]);
          if (kind != LibraryKind.live) {
            expect(
              events().where((e) => e.startsWith('player.')).last,
              'player.paused',
            );
          }
        } else if (scenario == _Case.stop) {
          await transition(AppLifecycleState.inactive);
          if (kind == LibraryKind.live) {
            session.playback.stop();
          } else {
            if (find.text('Exit playback').evaluate().isEmpty) {
              await tester.tap(find.byType(GcVideoSlot));
              await tester.pumpAndSettle();
            }
            await tap('Exit playback');
          }
          await tester.pumpAndSettle();
          await transition(AppLifecycleState.resumed);
          await tester.pump(const Duration(seconds: 10));
          expect(player.commands, ['open', 'stop']);
        } else if (scenario == _Case.relock) {
          await transition(AppLifecycleState.inactive);
          db.relockGroups();
          await tester.pumpAndSettle();
          expect(player.commands, ['open', 'stop']);
          await transition(AppLifecycleState.resumed);
          expect(db.groupAccess(group), GroupAccess.locked);
        } else if (scenario != _Case.shutdown) {
          final state = switch (scenario) {
            _Case.paused => AppLifecycleState.paused,
            _Case.detached => AppLifecycleState.detached,
            _ => AppLifecycleState.hidden,
          };
          await transition(state);
          expect(
            events(),
            containsAllInOrder(['app.${state.name}', 'player.stopped']),
          );
          if (scenario == _Case.expiry)
            now = now.add(const Duration(minutes: 5));
          await transition(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
          expect(player.commands, ['open', 'stop']);
          if (scenario == _Case.expiry)
            expect(db.groupAccess(group), GroupAccess.locked);
        }
        await shutdown();
        expect(player.commands, ['open', 'stop']);
        expect(
          events()
              .where((e) => e.startsWith('player.'))
              .toList()
              .reversed
              .take(2),
          ['player.closed', 'player.stopped'],
        );
        expect(trace.truncated, isFalse);
      });
    }
  }
}
