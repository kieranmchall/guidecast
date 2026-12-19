import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_presentation/playback_presentation.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'home_fixture.dart';

class _Picture implements GcSoftwareVideoFeed {
  GcVideoConversion? result;
  @override
  bool Function(Uint8List) get valid =>
      (_) => true;
  @override
  void Function(Uint8List, GcVideoConversion) get complete =>
      (_, conversion) => result = conversion;
  final _frames =
      StreamController<
        ({Uint8List? rgba, int? textureId, int columns, int rows})?
      >.broadcast(sync: true);
  @override
  Stream<({Uint8List? rgba, int? textureId, int columns, int rows})?>
  get frames => _frames.stream;

  void show(int phase) {
    result = null;
    final pixels = Uint8List(320 * 180 * 4);
    for (var i = 0; i < pixels.length; i += 4) {
      final x = i ~/ 4 % 320, y = i ~/ 1280;
      pixels[i] = (x + phase) % 256;
      pixels[i + 1] = y;
      pixels[i + 2] = 180;
      pixels[i + 3] = 255;
    }
    _frames.add((rgba: pixels, textureId: null, columns: 320, rows: 180));
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadHomeFonts();
  });
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform holds return to the playing preview from the grid and groups',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        db.beginGuide(GuideSource.provider)
          ..stage([
            for (final name in ['River', 'Bay']) ...[
              GuideStation(name),
              GuideInterval(
                name,
                homeDate.subtract(const Duration(hours: 1)),
                homeDate,
                '$name earlier',
              ),
              GuideInterval(
                name,
                homeDate,
                homeDate.add(const Duration(hours: 1)),
                '$name news',
              ),
            ],
          ])
          ..commit(homeDate);
        db.beginSection(LibraryKind.live)
          ..stage([
            GroupRow('g', 'Local'),
            GroupRow('p', 'Extra'),
            ListingRow('1', 'River TV', groups: ['g', 'p'], guideId: 'River'),
            ListingRow('2', 'Bay TV', groups: ['g'], guideId: 'Bay'),
          ])
          ..commit(success: homeDate);
        final grant = LibraryKey(LibraryKind.live, 'p');
        db.setProtected(grant, enabled: true);
        db.unlockGroup(grant);
        for (final kind in [LibraryKind.movies, LibraryKind.series]) {
          db.beginSection(kind).commit(success: homeDate);
        }
        final account = VaultAccount.generate(), vault = FakeVaultStore();
        final handle = vault.open(account);
        await handle.replace(
          ProviderCredentials(
            'https://fixture.invalid',
            'synthetic',
            'fixture',
          ),
        );
        handle.close();
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        final player = ScriptedPlayer(), picture = _Picture();
        addTearDown(picture._frames.close);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              now: () => homeDate,
              video: (_) => GcVideoPicture(feed: picture),
              openSession: () => GuidecastSession(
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
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        final back = tv
            ? LogicalKeyboardKey.browserBack
            : LogicalKeyboardKey.escape;
        final input = tv ? 'windows' : 'macos';
        Future<void> down() => tester.sendKeyDownEvent(back, platform: input);
        Future<void> repeat() =>
            tester.sendKeyRepeatEvent(back, platform: input);
        Future<void> up() => tester.sendKeyUpEvent(back, platform: input);
        Future<void> tapBack() async {
          await down();
          await up();
          await tester.pumpAndSettle();
        }

        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> tap(String label) async {
          await tester.tap(find.text(label).first);
          await tester.pumpAndSettle();
        }

        final full = find.byType(PlaybackOverlay);
        GcTimeline grid() => tester.widget<GcTimeline>(find.byType(GcTimeline));
        Future<void> frame(int phase, String stage) async {
          picture.show(phase);
          for (var i = 0; picture.result == null && i < 100; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
          }
          expect(picture.result, GcVideoConversion.presented, reason: stage);
          await tester.pumpAndSettle();
          final image = find.byType(GcVideoPicture);
          expect(image, findsOneWidget);
          final center = tester.getCenter(image);
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final picture = await shot;
            final bytes = (await picture.toByteData())!.buffer.asUint8List();
            final index =
                (center.dy.floor() * tester.view.physicalSize.width.toInt() +
                    center.dx.floor()) *
                4;
            picture.dispose();
            expect(
              bytes[index],
              closeTo((160 + phase) % 256, 3),
              reason: stage,
            );
            expect(bytes[index + 2], closeTo(180, 2));
            final path = Platform.environment['GUIDECAST_EVIDENCE'];
            if (path != null)
              await File('$path/$platform-$stage.rgba.gz')
                  .writeAsBytes(gzip.encode(bytes));
          });
        }

        await tap('Live TV');
        await tap('Local');
        await tap('River news');
        final session = tester
            .widget<LiveBrowser>(find.byType(LiveBrowser))
            .session;
        final generation = session.generation;
        void oneTune() {
          expect(player.commands, ['open']);
          expect(session.generation, generation);
          expect(session.channelId, '1');
          expect(network.requests, 0);
        }

        await frame(0, 'playing');
        await key(choose);
        expect(full, findsOneWidget);
        await frame(40, 'initial-full');
        await tapBack();
        expect(full, findsOneWidget);
        await tapBack();
        expect(full, findsNothing);
        await key(LogicalKeyboardKey.arrowDown);
        expect(grid().description, contains('Bay news'));
        final start = grid().start;
        await key(LogicalKeyboardKey.keyI);
        expect(find.text('Close'), findsOneWidget);
        await down();
        await tester.pumpAndSettle();
        await repeat();
        await tester.pump(const Duration(seconds: 1));
        await up();
        await tester.pumpAndSettle();
        expect(find.text('Close'), findsNothing);
        expect(full, findsNothing);
        expect(grid().description, contains('Bay news'));
        expect(grid().focusNode.hasPrimaryFocus, isTrue);

        for (final group in [false, true]) {
          final stage = group ? 'group' : 'grid';
          if (group) await tapBack();
          expect(grid().focusNode.hasPrimaryFocus, !group);
          final focus = FocusManager.instance.primaryFocus;
          await frame(60, '$stage-preview');
          await down();
          await tester.pump(const Duration(milliseconds: 499));
          await repeat();
          expect(full, findsNothing);
          expect(grid().description, contains('Bay news'));
          oneTune();
          await tester.pump(const Duration(milliseconds: 1));
          await tester.pumpAndSettle();
          expect(full, findsOneWidget);
          await repeat();
          await tester.pump(const Duration(milliseconds: 650));
          await up();
          await tester.pumpAndSettle();
          expect(full, findsOneWidget);
          await frame(120, '$stage-full');
          await frame(170, '$stage-moving');
          oneTune();
          await tapBack();
          expect(full, findsOneWidget);
          await tapBack();
          expect(full, findsNothing);
          expect(FocusManager.instance.primaryFocus, same(focus));
          expect(grid().description, contains('Bay news'));
          expect(grid().start, start);
          await frame(210, '$stage-return');
          oneTune();
        }
        await key(LogicalKeyboardKey.arrowRight);
        expect(grid().focusNode.hasPrimaryFocus, isTrue);
        const left = LogicalKeyboardKey.arrowLeft;
        await tester.sendKeyDownEvent(left);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.sendKeyUpEvent(left);
        await tester.pumpAndSettle();
        expect(grid().description, contains('Bay earlier'));
        expect(full, findsNothing);
        oneTune();
        await key(LogicalKeyboardKey.home);
        await down();
        await tester.pump(const Duration(milliseconds: 300));
        session.stop();
        await tester.pumpAndSettle();
        await repeat();
        await tester.pump(const Duration(seconds: 1));
        await up();
        await tester.pumpAndSettle();
        expect(full, findsNothing);
        expect(grid().focusNode.hasPrimaryFocus, isTrue);
        expect(grid().description, contains('Bay news'));
        expect(player.commands, ['open', 'stop']);
        await down();
        await tester.pump(const Duration(milliseconds: 500));
        await up();
        await tester.pumpAndSettle();
        expect(grid().description, contains('Bay earlier'));
        expect(full, findsNothing);
        // A fresh group tap still runs the host's normal Back action.
        await key(LogicalKeyboardKey.home);
        await key(LogicalKeyboardKey.arrowUp);
        expect(grid().description, contains('River news'));
        await key(choose);
        expect(player.commands, ['open', 'stop', 'open']);
        await tapBack();
        expect(grid().focusNode.hasPrimaryFocus, isFalse);
        await tapBack();
        expect(player.commands, ['open', 'stop', 'open', 'stop']);
        expect(full, findsNothing);

        // Revoking access while a hold is pending must retire the picture
        // and preserve the normal blocked-session action.
        await key(LogicalKeyboardKey.arrowRight);
        await key(choose);
        expect(session.channelId, '1');
        await down();
        await tester.pump(const Duration(milliseconds: 300));
        db.relockGroups();
        await tester.pumpAndSettle();
        await repeat();
        await tester.pump(const Duration(seconds: 1));
        await up();
        await tester.pumpAndSettle();
        expect(full, findsNothing);
        expect(find.byType(GcVideoPicture, skipOffstage: false), findsNothing);
        expect(find.textContaining('Stream refused'), findsOneWidget);
        expect(session.channelLabel, isNull);
        expect(player.commands, [
          'open',
          'stop',
          'open',
          'stop',
          'open',
          'stop',
        ]);
        expect(network.requests, 0);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
  }
}
