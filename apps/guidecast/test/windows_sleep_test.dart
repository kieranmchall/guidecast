import 'dart:convert';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:protection_presentation/protection_presentation.dart'
    show ProtectionGate;
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'home_fixture.dart';
import 'visibility_trace.dart';

enum _Wake { short, expired, expiredBehind, shortBehind }

enum _Surface {
  preview(LibraryKind.live),
  expanded(LibraryKind.live),
  movie(LibraryKind.movies),
  episode(LibraryKind.series);

  const _Surface(this.kind);
  final LibraryKind kind;
}

// Replay the native runner's lifecycle messages through Flutter's real decoder.
// No device is suspended and the scripted player never resolves a media URL.
Future<void> _send(WidgetTester tester, String message) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/lifecycle',
      ByteData.sublistView(utf8.encode(message)),
      null,
    );

void main() {
  final windows = TargetPlatformVariant.only(
    TargetPlatformVariant.desktop().values.singleWhere(
      (platform) => platform.name == 'windows',
    ),
  );
  for (final surface in _Surface.values) {
    for (final wake in _Wake.values) {
      final scenario = wake.name;
      final protected = wake != _Wake.short;
      testWidgets('Windows ${surface.name} sleep and wake · $scenario', (
        tester,
      ) async {
        const resume = 'AppLifecycleState.resumed';
        const suspend = 'AppLifecycleState.hidden';
        await _send(tester, resume);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.reset);

        var now = DateTime.utc(2027, 2, 5, 18);
        final db = MemoryDatabase();
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([
              GroupRow('g', 'Fixture group'),
              ListingRow(
                '1',
                'Fixture ${kind.name}',
                groups: ['g'],
                format: kind == LibraryKind.movies ? 'mp4' : null,
                guideId: kind == LibraryKind.live ? 'a' : null,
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
        db.cacheMovie(
          '1',
          'Fixture movies',
          TitleExtras(summary: 'Synthetic film'),
        );
        db.cacheEpisodes('1', 'Fixture series', [
          EpisodeRow('2', 'Pilot', season: 1, number: 1, format: 'mkv'),
          EpisodeRow('3', 'Next', season: 1, number: 2, format: 'mkv'),
        ]);
        final group = LibraryKey(surface.kind, 'g');
        if (protected) {
          db.setProtected(group, enabled: true);
          db.unlockGroup(group);
        }
        final vault = FakeVaultStore(), account = VaultAccount.generate();
        final handle = vault.open(account);
        await handle.replace(
          ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
        );
        handle.close();
        final player = ScriptedPlayer();
        final trace = VisibilityTrace(player);
        addTearDown(trace.close);
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        await tester.pumpWidget(
          GcApp(
            home: SignedInLibrary(
              now: () => now,
              checkExpiryWhenInactive: true,
              video: (_) => const GcStatus(message: 'Synthetic picture'),
              openSession: () => GuidecastSession(
                OriginPolicy(),
                account: account,
                databasePath: 'unused',
                openDatabase: (_) => db,
                createPlayer: (_) => player,
                openVault: vault.open,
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

        Future<void> tap(String text) async {
          await tester.tap(find.text(text).hitTestable().first);
          await tester.pumpAndSettle();
        }

        switch (surface) {
          case _Surface.preview:
          case _Surface.expanded:
            await tap('Live TV');
            await tap('Bulletin');
            if (surface == _Surface.expanded) {
              await tester.sendKeyEvent(LogicalKeyboardKey.enter);
              await tester.pumpAndSettle();
              expect(
                tester.widget<GcVideoSlot>(find.byType(GcVideoSlot)).fullScreen,
                isTrue,
              );
            }
          case _Surface.movie:
            await tap('Movies');
            await tap('Fixture movies');
            await tap('Play');
          case _Surface.episode:
            await tap('Series');
            await tap('Fixture series');
            await tap('Season 1');
            await tap('Episode 1 · Pilot');
            await tap('Play episode');
        }
        expect(trace.hasAudio, isTrue);
        expect(trace.records.map((r) => r.event), [
          'player.opening',
          'player.playing',
        ]);

        // A focus change alone must not behave like system sleep.
        await _send(tester, 'AppLifecycleState.inactive');
        await _send(tester, resume);
        await tester.pumpAndSettle();
        expect(player.commands, ['open']);

        const position = Duration(seconds: 73);
        player.advance(position, duration: const Duration(minutes: 6));
        await tester.pumpAndSettle();
        if (surface == _Surface.episode) {
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(trace.records.last.event, 'player.paused');
        }
        if (surface == _Surface.movie) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
          expect(find.text('Seek to 1:23'), findsOneWidget);
          // The periodic checkpoint has not run. Suspend must persist the
          // actual position, never the held key's uncommitted preview.
          expect(db.progress.read(ProgressKey.movie('1')), isNull);
        }
        await _send(tester, suspend);
        // The player must release even if the platform provides no frame
        // between the power broadcast and suspension.
        expect(player.commands, ['open', 'stop']);
        await _send(tester, suspend);
        await tester.pump();
        expect(player.commands, ['open', 'stop']);
        expect(
          trace.records.map((r) => r.event),
          containsAllInOrder(['app.hidden', 'player.stopped']),
        );
        if (surface.kind != LibraryKind.live) {
          final key = surface == _Surface.movie
              ? ProgressKey.movie('1')
              : ProgressKey.episode('1', '2');
          expect(db.progress.read(key)?.position, position);
        }

        // Move wall time without delivering timers, as on a sleeping machine.
        final policy = tester
            .widget<ProtectionGate>(
              find.byType(ProtectionGate, skipOffstage: false),
            )
            .bloc
            .policy;
        final shortWake = wake == _Wake.short || wake == _Wake.shortBehind;
        now = now.add(Duration(minutes: shortWake ? 1 : 5));
        if (wake == _Wake.expiredBehind || wake == _Wake.shortBehind) {
          await _send(tester, 'AppLifecycleState.inactive');
          await _send(tester, 'AppLifecycleState.inactive');
          expect(policy.accountGuard()(), isFalse);
          expect(
            db.groupAccess(group),
            shortWake ? GroupAccess.unlocked : GroupAccess.locked,
          );
          await tester.pump();
          expect(player.commands, ['open', 'stop']);
          expect(find.text('Synthetic picture'), findsNothing);
          expect(find.text('Group protection'), findsNothing);
          if (shortWake) {
            // Activation at the original deadline must still relock.
            now = now.add(const Duration(minutes: 4));
          } else {
            expect(
              find.textContaining('Fixture ${surface.kind.name}'),
              findsNothing,
            );
            expect(find.textContaining('Bulletin'), findsNothing);
            expect(find.textContaining('Pilot'), findsNothing);
            expect(find.byType(GcSeekBar), findsNothing);
          }
        }
        await _send(tester, resume);
        expect(policy.accountGuard()(), isTrue);
        if (protected) {
          // No pump yet. Recheck elapsed time before rendering the first frame.
          expect(db.groupAccess(group), GroupAccess.locked);
        }
        await _send(tester, resume);
        if (surface == _Surface.movie) {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        }
        await tester.pumpAndSettle();
        if (protected) {
          expect(db.groupAccess(group), GroupAccess.locked);
          expect(
            find.textContaining('Fixture ${surface.kind.name}'),
            findsNothing,
          );
          expect(find.textContaining('Bulletin'), findsNothing);
          expect(find.textContaining('Pilot'), findsNothing);
        }
        await tester.pump(const Duration(seconds: 12));
        expect(find.byType(GcSeekBar), findsNothing);
        expect(player.seeks, isEmpty);
        expect(player.commands, ['open', 'stop']);
        expect(trace.changedGeneration, isFalse);
        expect(trace.truncated, isFalse);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
        expect(player.commands, ['open', 'stop']);
        expect(trace.records.last.event, 'player.closed');
      }, variant: windows);
    }
  }

  testWidgets('Windows foreground return waits for a fresh channel choice', (
    tester,
  ) async {
    const resume = 'AppLifecycleState.resumed';
    const suspend = 'AppLifecycleState.hidden';
    await _send(tester, resume);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.reset);
    final db = MemoryDatabase();
    db.beginSection(LibraryKind.live)
      ..stage([
        GroupRow('g', 'Local'),
        ListingRow('1', 'Coast', groups: ['g'], guideId: 'a'),
      ])
      ..commit(success: homeDate);
    final player = await mountHome(
      tester,
      false,
      db,
      FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
    );
    final trace = VisibilityTrace(player);
    addTearDown(trace.close);
    await tester.tap(find.text('Live TV').hitTestable());
    await tester.pumpAndSettle();
    final programme = find.text('Coastal news').hitTestable();
    await tester.tap(programme);
    await tester.pumpAndSettle();
    expect(player.commands, ['open']);
    // A quick sleep/wake pair may be waiting on the same event loop turn.
    await _send(tester, suspend);
    await _send(tester, resume);
    await tester.pumpAndSettle();
    expect(player.commands, ['open', 'stop']);
    expect(find.text('Synthetic picture'), findsNothing);
    expect(trace.changedGeneration, isFalse);
    await tester.tap(programme);
    await tester.pumpAndSettle();
    expect(player.commands, ['open', 'stop', 'open']);
    expect(find.text('Synthetic picture'), findsOneWidget);
    expect(trace.changedGeneration, isTrue);
    await _send(tester, suspend);
    await _send(tester, resume);
    await tester.pumpAndSettle();
    expect(player.commands, ['open', 'stop', 'open', 'stop']);
    expect(find.text('Synthetic picture'), findsNothing);
    await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    await tester.pumpAndSettle();
    expect(trace.records.last.event, 'player.closed');
  }, variant: windows);
}
