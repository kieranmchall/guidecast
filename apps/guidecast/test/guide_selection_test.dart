import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_presentation/playback_presentation.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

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
    testWidgets('$platform transient access failures stay redacted', (
      tester,
    ) async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      db.beginSection(LibraryKind.live)
        ..stage([ListingRow('1', 'Station')])
        ..commit();
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials('https://provider.invalid', 'synthetic', 'fixture'),
      );
      final player = ScriptedPlayer();
      addTearDown(player.dispose);
      final session = PlaybackSession(
        XtreamLive(player, vault, OriginPolicy(), db),
      );
      addTearDown(session.dispose);
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: LiveBrowser(
            session: session,
            surface: (_) => const GcStatus(message: 'Synthetic picture'),
            channels: (_, _) => const GcStatus(message: 'Ready'),
            openSettings: () => fail('Unexpected settings'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final (error, guidance) in [
        (DatabaseFailure.busy, 'Library busy. Try again later. (L103)'),
        (
          StateError('private-fixture'),
          'Couldn’t check channel access. (L100)',
        ),
      ]) {
        var denyOnce = false;
        session.tune(
          LiveChannel.fromSearch(
            '1',
            label: 'Station',
            current: () {
              if (!denyOnce) return true;
              denyOnce = false;
              throw error;
            },
          ),
        );
        denyOnce = true;
        await tester.pumpAndSettle();
        expect(find.textContaining(guidance), findsOneWidget);
        expect(find.textContaining('private-fixture'), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('private-fixture|Station')),
          findsNothing,
        );
        expect(find.text('Synthetic picture'), findsNothing);
        expect(session.channelId, isNull);
        expect(player.commands, isEmpty);
        await tester.tap(find.text('Exit playback'));
        await tester.pumpAndSettle();
        expect(find.text('Ready'), findsOneWidget);
      }
    });

    testWidgets('$platform guide keeps one tune through preview and controls', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final now = DateTime.utc(2026, 12, 17, 19, 40);
      final later = now.add(const Duration(minutes: 20));
      final db = MemoryDatabase();
      db.beginGuide(GuideSource.provider)
        ..stage([
          for (final station in ['City', 'Lake']) ...[
            GuideStation(station),
            GuideInterval(
              station,
              now.subtract(const Duration(minutes: 40)),
              later,
              '$station news',
            ),
            GuideInterval(
              station,
              later,
              later.add(const Duration(hours: 1)),
              '$station later',
            ),
          ],
        ])
        ..commit(now);
      db.beginSection(LibraryKind.live)
        ..stage([
          GroupRow('g', 'Local'),
          GroupRow('p', 'Private'),
          ListingRow('1', 'City TV', groups: ['g', 'p'], guideId: 'City'),
          ListingRow('2', 'Lake TV', groups: ['g'], guideId: 'Lake'),
          GroupRow('mapped', 'Regional'),
          ListingRow('3', 'Valley TV', groups: ['g', 'mapped']),
        ])
        ..commit(success: now);
      final shared = LibraryKey(LibraryKind.live, 'p');
      db.setProtected(shared, enabled: true);
      db.unlockGroup(shared);
      for (final kind in [LibraryKind.movies, LibraryKind.series]) {
        db.beginSection(kind).commit(success: now);
      }
      final store = FakeVaultStore(), account = VaultAccount.generate();
      final handle = store.open(account);
      await handle.replace(
        ProviderCredentials('https://provider.invalid', 'synthetic', 'fixture'),
      );
      handle.close();
      final player = ScriptedPlayer();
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
      final choose = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      Future<void> tap(String label) async {
        await tester.tap(find.text(label).first);
        await tester.pumpAndSettle();
      }

      Future<void> back() async {
        if (tv) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await tester.pumpAndSettle();
      }

      Future<void> capture(String stage) async {
        final directory = Platform.environment['GUIDECAST_EVIDENCE'];
        if (directory == null) return;
        final shot = captureImage(tester.element(find.byType(GcApp)));
        await tester.runAsync(() async {
          final image = await shot;
          final bytes = await image.toByteData();
          image.dispose();
          await File('$directory/$platform-$stage.rgba')
              .writeAsBytes(bytes!.buffer.asUint8List());
        });
      }

      GcTimeline guide() => tester.widget<GcTimeline>(find.byType(GcTimeline));
      final full = find.byType(PlaybackOverlay);
      await tap('Live TV');
      await tap('Local');
      expect(player.commands, isEmpty);
      expect(guide().openPreview, isNull);
      await tap('City news');
      expect(player.commands, ['open']);
      expect(session.playback.channelId, '1');
      final first = guide().openPreview!;
      await key(LogicalKeyboardKey.arrowDown);
      expect(guide().description, contains('Lake TV · Lake news'));
      await key(LogicalKeyboardKey.arrowRight);
      await key(choose);
      expect(find.text('Close'), findsOneWidget);
      await back();
      expect(player.commands, ['open']);
      await key(LogicalKeyboardKey.home);
      expect(guide().description, contains('Lake TV · Lake news'));
      final held = await tester.startGesture(
        tester.getCenter(find.text('Synthetic picture')),
      );
      await key(choose);
      await held.up();
      await tester.pumpAndSettle();
      expect(full, findsNothing);
      expect(session.playback.channelId, '2');
      const switched = ['open', 'stop', 'open'];
      expect(player.commands, switched);
      first.open();
      await tester.pumpAndSettle();
      expect(full, findsNothing);
      await capture('preview');
      await key(choose);
      expect(full, findsOneWidget);
      expect(find.textContaining('Lake TV'), findsWidgets);
      await key(choose);
      expect(find.text('Exit playback'), findsOneWidget);
      expect(find.text('Synthetic picture'), findsOneWidget);
      await capture('controls');
      // Valley has never been tuned. Its manual mapping can hide Lake's
      // programme even though Lake and its history still permit playback.
      final mapped = LibraryKey(LibraryKind.live, 'mapped');
      db.saveGuideSettings(
        '3',
        const GuideSettings(manual: (source: GuideSource.provider, id: 'Lake')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Now · Lake news'), findsOneWidget);
      db.setProtected(mapped, enabled: true);
      await tester.pumpAndSettle();
      final titles = RegExp('Lake news|Lake later');
      expect(find.textContaining(titles), findsNothing);
      expect(find.bySemanticsLabel(titles), findsNothing);
      expect(find.textContaining('Now · No listing'), findsOneWidget);
      expect(find.text('Synthetic picture'), findsOneWidget);
      expect(session.playback.channelId, '2');
      expect(player.commands, switched);
      await capture('mapping-relocked');
      db.setProtected(mapped, enabled: false);
      db.saveGuideSettings('3', const GuideSettings());
      await tester.pumpAndSettle();
      expect(find.textContaining('Now · Lake news'), findsOneWidget);
      final controls = tester.widget<PlaybackOverlay>(full).switching!;
      expect(controls.canReturn, isTrue);
      expect(controls.canStep(forward: false), isTrue);
      if (tv) controls.step(forward: false);
      db.relockGroups();
      if (!tv) controls.previous();
      // The step timer must be retired even if the lock opens before
      // its debounce period expires.
      await tester.pump();
      await tester.pump();
      expect(controls.canReturn, isFalse);
      expect(find.text('Previous channel'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('City TV|City news')), findsNothing);
      db.unlockGroup(shared);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 200));
      controls.previous();
      expect(player.commands, switched);
      await back();
      expect(full, findsOneWidget);
      expect(find.text('Exit playback'), findsNothing);
      await back();
      expect(full, findsNothing);
      expect(guide().focusNode.hasPrimaryFocus, isTrue);
      await capture('returned');
      expect(guide().description, contains('Lake TV · Lake news'));
      expect(player.commands, switched);
      await key(LogicalKeyboardKey.arrowDown);
      expect(guide().description, contains('Valley TV · No listings'));
      await tester.tapAt(tester.getCenter(find.text('Synthetic picture')));
      await tester.pumpAndSettle();
      expect(full, findsOneWidget);
      expect(session.playback.channelId, '2');
      await tester.tapAt(tester.getCenter(find.text('Synthetic picture')));
      await tester.pumpAndSettle();
      expect(find.text('Exit playback'), findsOneWidget);
      await back();
      await back();
      expect(guide().description, contains('Valley TV · No listings'));
      expect(player.commands, switched);
      await key(choose);
      expect(session.playback.channelId, '3');
      expect(player.commands, [...switched, 'stop', 'open']);
      final stale = guide().openPreview!;
      db.setProtected(LibraryKey(LibraryKind.live, 'g'), enabled: true);
      stale.open();
      await tester.pumpAndSettle();
      expect(find.textContaining('Stream refused'), findsOneWidget);
      expect(find.textContaining('Valley TV'), findsNothing);
      expect(session.playback.channelLabel, isNull);
      expect(session.playback.information, isNull);
      expect(find.text('Synthetic picture', skipOffstage: false), findsNothing);
      expect(
        find.bySemanticsLabel(RegExp('City TV|Lake TV|Valley TV')),
        findsNothing,
      );
      expect(
        find.textContaining('(L101) Return to the library.'),
        findsOneWidget,
      );
      final focus = FocusManager.instance.primaryFocus!.context!;
      expect(
        find.descendant(
          of: find.byWidget(focus.widget),
          matching: find.text('Exit playback'),
        ),
        findsOneWidget,
      );
      await capture('preview-relocked');
      expect(player.commands, [...switched, 'stop', 'open', 'stop']);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    });
  }
}
