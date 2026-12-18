import 'dart:async';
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

/// Release transport, playing and frame arrival independently.
final class _Player extends SessionPlayer implements GcVideoFeed {
  final commands = <String>[];
  final pictures =
      StreamController<
        ({Uint8List? rgba, int? textureId, int columns, int rows})?
      >.broadcast(sync: true);
  @override
  Stream<({Uint8List? rgba, int? textureId, int columns, int rows})?>
  get frames => pictures.stream;
  int? active;

  @override
  void load(Tune tune, MediaSource source) {
    expect(active, isNull);
    active = tune.generation;
    commands.add('open');
  }

  @override
  void release() {
    if (active != null) commands.add('stop');
    active = null;
    pictures.add(null);
  }

  @override
  void dispose() {
    super.dispose();
    pictures.close();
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
    testWidgets('$platform two activations expand one pending live tune', (
      tester,
    ) async {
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
        ProviderCredentials('https://provider.invalid', 'synthetic', 'fixture'),
      );
      handle.close();
      final player = _Player();
      final network = FakeNetworkTransport(
        (_, _) => throw NetworkFailure.offline,
      );
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: SignedInLibrary(
            now: () => now,
            video: (_) => GcVideoPicture(feed: player),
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
      Future<void> tap(String label) async {
        await tester.tap(find.text(label).first);
        await tester.pumpAndSettle();
      }

      final choose = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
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

      Future<void> capture(String name) async {
        final path = Platform.environment['GUIDECAST_EVIDENCE'];
        if (path == null && name != 'started') return;
        final shot = captureImage(tester.element(find.byType(GcApp)));
        await tester.runAsync(() async {
          final image = await shot;
          final data = await image.toByteData();
          image.dispose();
          final bytes = data!.buffer.asUint8List();
          if (name == 'started') {
            // The middle of the synthetic 320×180 gradient is visible in
            // both aspect ratios, away from letterboxing and controls.
            final width = tester.view.physicalSize.width.toInt();
            final middle = bytes.length ~/ 2 + width * 2;
            expect(bytes[middle], closeTo(127, 2));
            expect(bytes[middle + 1], closeTo(90, 2));
            expect(bytes[middle + 2], 180);
            expect(bytes[middle + 3], 255);
          }
          if (path != null) {
            await File('$path/$platform-$name.rgba').writeAsBytes(bytes);
          }
        });
      }

      final full = find.byType(PlaybackOverlay);
      Finder message(String text) =>
          find.descendant(of: full, matching: find.textContaining(text));
      await tap('Live TV');
      await tap('Coast news');
      expect(player.commands, ['open']);
      final coast = player.active!;
      expect(full, findsNothing);
      await tap('Coast news');
      expect(full, findsOneWidget);
      expect(message('Coast TV'), findsOneWidget);
      expect(message('Connecting'), findsOneWidget);
      expect(find.byType(GcVideoPicture), findsNothing);
      await capture('pending');
      await back();
      expect(full, findsNothing);
      expect(find.textContaining('Coast TV · Coast news'), findsOneWidget);
      expect(
        tester
            .widget<GcTimeline>(find.byType(GcTimeline))
            .focusNode
            .hasPrimaryFocus,
        isTrue,
      );
      expect(player.active, coast);
      player.publish(PhaseChanged(coast, PlaybackPhase.buffering));
      await tester.pumpAndSettle();
      await key(choose);
      expect(full, findsOneWidget);
      expect(message('Reconnecting'), findsOneWidget);
      expect(message('Coast TV'), findsOneWidget);
      expect(player.commands, ['open']);
      await back();
      await key(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyDownEvent(choose);
      await tester.pumpAndSettle();
      await tester.sendKeyRepeatEvent(choose);
      await tester.pumpAndSettle();
      await tester.sendKeyUpEvent(choose);
      await tester.pumpAndSettle();
      expect(full, findsNothing);
      expect(player.commands, ['open', 'stop', 'open']);
      final harbour = player.active!;
      player.publish(PhaseChanged(coast, PlaybackPhase.playing));
      player.publish(PlaybackFailed(coast, PlayerFailure.decode));
      await key(choose);
      expect(full, findsOneWidget);
      expect(message('Harbour TV'), findsOneWidget);
      expect(message('Coast TV'), findsNothing);
      expect(find.byType(GcVideoPicture), findsNothing);
      player.publish(PhaseChanged(harbour, PlaybackPhase.playing));
      await tester.pumpAndSettle();
      expect(message('Harbour TV'), findsWidgets);
      expect(message('Waiting'), findsOneWidget);
      await tester.runAsync(() async {
        final pixels = Uint8List(320 * 180 * 4);
        for (var i = 0; i < pixels.length; i += 4) {
          pixels[i] = i ~/ 4 % 320 * 255 ~/ 320;
          pixels[i + 1] = i ~/ 1280;
          pixels[i + 2] = 180;
          pixels[i + 3] = 255;
        }
        player.pictures.add((
          textureId: null,
          rgba: pixels,
          columns: 320,
          rows: 180,
        ));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(message('Waiting'), findsNothing);
      await capture('started');
      expect(player.commands, ['open', 'stop', 'open']);
      await key(choose);
      expect(find.text('Exit playback'), findsOneWidget);
      await back();
      expect(full, findsOneWidget);
      await back();
      expect(full, findsNothing);
      expect(player.active, harbour);
      await tap('Coast news');
      await tap('Coast news');
      expect(full, findsOneWidget);
      expect(message('Coast TV'), findsOneWidget);
      expect(find.byType(GcVideoPicture), findsNothing);
      player.publish(PhaseChanged(player.active!, PlaybackPhase.playing));
      await tester.pumpAndSettle();
      expect(message('Waiting'), findsOneWidget);
      await back();
      expect(full, findsNothing);
      player.publish(PlaybackFailed(player.active!, PlayerFailure.unavailable));
      await tester.pumpAndSettle();
      expect(full, findsNothing);
      expect(
        find.textContaining('Select the channel for options'),
        findsOneWidget,
      );
      await key(choose);
      expect(find.text('Retry'), findsOneWidget);
      await back();
      await tap('Harbour later');
      await tap('Harbour later');
      expect(find.text('Close'), findsOneWidget);
      await back();
      final stale = tester
          .widget<GcTimeline>(find.byType(GcTimeline))
          .rows
          .expand((row) => row.cells);
      db.setProtected(LibraryKey(LibraryKind.live, 'g'), enabled: true);
      stale.firstWhere((c) => c.title == 'Coast news').choose();
      await tester.pumpAndSettle();
      expect(find.textContaining('Coast TV'), findsNothing);
      expect(full, findsNothing);
      expect(player.commands, ['open', 'stop', 'open', 'stop', 'open', 'stop']);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    });
  }
}
