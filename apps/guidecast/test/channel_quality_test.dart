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
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

Future<ByteData> font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  test(
    'save only a fresh picture from the active generation and refresh metadata',
    () async {
      final db = MemoryDatabase();
      db.beginSection(LibraryKind.live)
        ..stage([ListingRow('1', 'Same'), ListingRow('2', 'Same')])
        ..commit();
      final account = VaultAccount.generate(), store = FakeVaultStore();
      final handle = store.open(account);
      await handle.replace(
        ProviderCredentials('https://provider.invalid', 'test', 'fixture'),
      );
      handle.close();
      final diagnostics = MpvDiagnostics();
      final player = ScriptedPlayer();
      final session = GuidecastSession(
        OriginPolicy(),
        account: account,
        databasePath: 'unused',
        openDatabase: (_) => db,
        openVault: store.open,
        createPlayer: (_) => player,
        diagnostics: diagnostics,
        connect: (p) => ScopedNetworkClient(
          FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
          p,
          NetworkLimits(maxRetries: 0),
        ),
      );
      addTearDown(session.close);
      Future<void> settle() => Future<void>.delayed(Duration.zero);
      const metadata = (
        codec: VideoEncoding.hevc,
        width: 3840,
        height: 2160,
        fps: 59.94,
      );
      session.playback.tune(LiveChannel('1', label: 'Same'));
      await settle();
      player.video(metadata);
      await settle();
      expect(db.channelVideos({'1', '2'}), isEmpty);
      // No subsequent position or state event is needed for a still picture.
      diagnostics.onFirstFrame!(1);
      expect(db.channelVideos({'1'})['1'], (
        codec: ChannelCodec.hevc,
        width: 3840,
        height: 2160,
        fps: 59.94,
      ));
      player.video((codec: null, width: 720, height: 576, fps: null));
      await settle();
      expect(db.channelVideos({'1'})['1'], (
        codec: null,
        width: 720,
        height: 576,
        fps: null,
      ));
      session.playback.tune(LiveChannel('2', label: 'Same'));
      await settle();
      player.video(metadata);
      await settle();
      diagnostics.onFirstFrame!(1);
      player.publish(const VideoChanged(1, metadata));
      await settle();
      expect(db.channelVideos({'2'}), isEmpty);
      player.interrupt(PlayerFailure.refused);
      await settle();
      diagnostics.onFirstFrame!(2);
      await settle();
      expect(db.channelVideos({'2'}), isEmpty);
      expect(player.commands.where((s) => s == 'open'), hasLength(2));
    },
  );

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform large guide and favourites retain aligned watched quality',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        final saved = DateTime.utc(2026, 12, 18);
        final section = db.beginSection(LibraryKind.live)
          ..stage([GroupRow('g', 'News')]);
        for (var page = 0; page < 20; page++) {
          section.stage([
            for (var i = 1; i <= 500; i++)
              ListingRow(
                '${page * 500 + i}',
                'Station ${page * 500 + i}',
                groups: ['g'],
              ),
          ]);
        }
        section.commit(success: saved);
        for (final kind in [LibraryKind.movies, LibraryKind.series]) {
          db.beginSection(kind).commit(success: saved);
        }
        final account = VaultAccount.generate(), vault = FakeVaultStore();
        final handle = vault.open(account);
        await handle.replace(
          ProviderCredentials('https://provider.invalid', 'test', 'fixture'),
        );
        handle.close();
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        db.save(LibraryKey(LibraryKind.live, '1'), enabled: true);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              now: () => saved,
              onTune: (_, _) => fail('Unexpected tune'),
              openSession: () => GuidecastSession(
                OriginPolicy(),
                account: account,
                databasePath: 'unused',
                openDatabase: (_) => db,
                openVault: vault.open,
                createPlayer: (_) => ScriptedPlayer(),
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
          await tester.tap(find.text(text).first);
          await tester.pumpAndSettle();
        }

        await tap('Live TV');
        await tap('News');
        final channelLane = tester.getRect(find.text('Channel'));
        final step =
            tester.getTopLeft(find.text('Station 2')).dy -
            tester.getTopLeft(find.text('Station 1')).dy;
        db.observeChannel('1', (
          codec: ChannelCodec.hevc,
          width: 3840,
          height: 2160,
          fps: 59.94,
        ));
        db.observeChannel('2', (
          codec: ChannelCodec.h264,
          width: 1920,
          height: 1080,
          fps: 50.0,
        ));
        db.observeChannel('4', (
          codec: null,
          width: 720,
          height: 576,
          fps: null,
        ));
        await tester.pumpAndSettle();
        const first = 'HEVC · 3840×2160 · 59.94 fps';
        const second = 'H.264 · 1920×1080 · 50 fps';
        expect(find.text(first), findsOneWidget);
        expect(find.text(second), findsOneWidget);
        expect(find.text('720×576'), findsOneWidget);
        expect(tester.getRect(find.text('Channel')), channelLane);
        final a = tester.getRect(find.text(first)),
            b = tester.getRect(find.text(second));
        expect(a.left, b.left);
        expect(b.top - a.top, step);
        expect(
          a.top,
          greaterThanOrEqualTo(tester.getBottomLeft(find.text('Station 1')).dy),
        );
        Future<void> evidence(String name) async {
          final directory = Platform.environment['GUIDECAST_EVIDENCE'];
          if (directory == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$directory/$platform-$name.rgba')
                .writeAsBytes(bytes!.buffer.asUint8List());
          });
        }

        await evidence('guide');
        final grid = tester.widget<GcTimeline>(find.byType(GcTimeline));
        grid.focusNode.requestFocus();
        await tester.pumpAndSettle();
        for (var i = 0; i < 12; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          expect(tester.getRect(find.text('Channel')), channelLane);
        }
        expect(find.text(first), findsNothing);
        expect(find.text('Station 13'), findsOneWidget);
        await evidence('unwatched');
        await tap('Favourites');
        final favouritesLane = tester.getRect(find.text('Channel'));
        expect(favouritesLane.left, channelLane.left);
        expect(favouritesLane.right, channelLane.right);
        expect(find.text(first), findsOneWidget);
        expect(find.text(second), findsNothing);
        db.setProtected(LibraryKey(LibraryKind.live, 'g'), enabled: true);
        await tester.pumpAndSettle();
        expect(find.text(first), findsNothing);
      },
    );
  }
}
