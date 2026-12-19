import 'dart:io';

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
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'home_fixture.dart' show loadHomeFonts;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadHomeFonts();
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets('$platform short Back reaches now before leaving the grid', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);

      DateTime at(int minutes) => DateTime(2027, 1, 1, 20, minutes).toUtc();
      var now = at(15);
      final db = MemoryDatabase();
      db.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('city'),
          GuideStation('lake'),
          GuideStation('sport'),
          GuideInterval('sport', at(-60), at(90), 'Match'),
          GuideInterval('sport', at(0), at(30), 'Report'),
          GuideInterval('sport', at(30), at(45), 'Analysis'),
          GuideInterval('sport', at(90), at(120), 'Highlights'),
          GuideInterval('city', at(-30), at(90), 'City news'),
          GuideInterval('lake', at(-30), at(0), 'Afternoon'),
          GuideInterval('lake', at(0), at(30), 'Harbour'),
          GuideInterval('lake', at(30), at(60), 'Crossing'),
          GuideInterval('lake', at(60), at(90), 'Island'),
        ])
        ..commit(now);
      db.beginSection(LibraryKind.live)
        ..stage([
          GroupRow('g', 'Local'),
          for (var i = 0; i < 50; i++) GroupRow('g$i', 'Region $i'),
          ListingRow('1', 'City TV', groups: ['g'], guideId: 'city'),
          ListingRow('2', 'Lake TV', groups: ['g'], guideId: 'lake'),
          ListingRow('3', 'Sport', groups: ['g'], guideId: 'sport'),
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
      Future<void> tap(String label) async {
        await tester.tap(find.text(label).first);
        await tester.pumpAndSettle();
      }

      Future<void> key(LogicalKeyboardKey? key) async {
        if (key == null) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(
            key,
            platform: key == LogicalKeyboardKey.browserBack
                ? 'windows'
                : 'android',
          );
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

      GcTimeline grid() => tester.widget<GcTimeline>(find.byType(GcTimeline));
      void check(
        String title, {
        bool group = false,
        String channel = 'Lake TV',
      }) {
        expect(grid().description, contains('$channel · $title'));
        expect(grid().focusNode.hasPrimaryFocus, !group);
        expect(
          tester.widget<GcGroupsPane>(find.byType(GcGroupsPane)).selected,
          'g',
        );
        if (group) {
          final target = FocusManager.instance.primaryFocus!.context!;
          expect(
            find
                .descendant(
                  of: find.byWidget(target.widget),
                  matching: find.text('Local'),
                )
                .hitTestable(),
            findsOneWidget,
          );
        }
        expect(player.commands, ['open']);
        expect(session.playback.channelId, '1');
      }

      const right = LogicalKeyboardKey.arrowRight;
      const left = LogicalKeyboardKey.arrowLeft;
      await tap('Live TV');
      await tap('Local');
      await tap('City news');
      await key(LogicalKeyboardKey.arrowDown);
      check('Harbour');
      final start = grid().start;
      for (final back in [
        left,
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.browserBack,
        null,
      ]) {
        await key(right);
        await key(right);
        check('Island');
        if (back == left) {
          await tester.drag(find.text('Local'), const Offset(0, -1350));
          await tester.pumpAndSettle();
          expect(find.text('Local').hitTestable(), findsNothing);
          await capture('future');
        }
        await key(back);
        check('Crossing');
        if (back == left) await capture('earlier');
        await key(back);
        check('Harbour');
        if (back == left) await capture('now');
        await key(back);
        check('Harbour', group: true);
        expect(grid().start, start);
        if (back == left) await capture('group');
        await key(right);
        check('Harbour');
        expect(grid().start, start);
      }

      // A long match resumes after two interruptions. Crossing the
      // window boundary must not jump back over either interruption.
      await key(LogicalKeyboardKey.arrowDown);
      check('Report', channel: 'Sport');
      for (final title in ['Analysis', 'Match', 'Highlights']) {
        await key(right);
        check(title, channel: 'Sport');
      }
      expect(grid().start, at(60));
      for (final title in ['Match', 'Analysis', 'Report']) {
        await key(tv ? null : left);
        check(title, channel: 'Sport');
        await capture('overlap-$title');
      }
      await key(left);
      check('Report', channel: 'Sport', group: true);
      await key(right);
      check('Report', channel: 'Sport');
      await key(LogicalKeyboardKey.arrowUp);
      check('Harbour');

      // The programme becomes current between key down and release, before
      // the minute refresh. Its previous neighbour is now in the past.
      await key(right);
      await tester.sendKeyDownEvent(left);
      now = at(30);
      await tester.sendKeyUpEvent(left);
      await tester.pumpAndSettle();
      check('Crossing', group: true);
      expect(grid().now, now);
      await key(right);
      check('Crossing');
      expect(grid().now, now);
      await tester.sendKeyDownEvent(left);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyUpEvent(left);
      await tester.pumpAndSettle();
      check('Harbour');
      await tester.pump(const Duration(seconds: 1));
      check('Harbour');
      await key(left);
      check('Harbour', group: true);
      expect(network.requests, 0);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    });
  }
}
