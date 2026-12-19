import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Offset, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'search_availability_test.dart' show font;

const _count = 59;
final _now = DateTime.utc(2026, 12, 18, 14);
String _channel(int i) =>
    i.isEven ? 'Nova $i' : 'Nova $i · Coast and countryside regional news';

MemoryDatabase _library() {
  final db = MemoryDatabase();
  for (final kind in LibraryKind.values) {
    db.beginSection(kind)
      ..stage([
        GroupRow('g', 'Local'),
        for (var i = 0; i < _count; i++)
          ListingRow(
            '$i',
            kind == LibraryKind.live ? _channel(i) : 'Nova ${kind.name} $i',
            groups: ['g'],
            guideId: 's$i',
          ),
      ])
      ..commit(success: _now);
  }
  db.beginGuide(GuideSource.provider)
    ..stage([
      for (var i = 0; i < _count; i++) ...[
        GuideStation('s$i'),
        GuideInterval(
          's$i',
          _now,
          _now.add(const Duration(hours: 1)),
          'Nova guide $i',
        ),
      ],
    ])
    ..commit(_now);
  return db;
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

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform Search channels stay aligned across windows, preview and Back',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final db = _library();
        final vault = FakeVaultStore(), account = VaultAccount.generate();
        final handle = vault.open(account);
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
              now: () => _now,
              video: (_) => const GcStatus(message: 'Synthetic'),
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

        Future<void> show(Finder target) async {
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
        }

        Future<void> choose(Finder target) async {
          await show(target);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        Future<void> key(LogicalKeyboardKey code) async {
          await tester.sendKeyEvent(code, platform: tv ? 'android' : 'macos');
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          if (tv) {
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
          } else {
            await key(LogicalKeyboardKey.escape);
          }
        }

        Future<void> capture(String state) async {
          final folder = Platform.environment['GUIDECAST_EVIDENCE'];
          if (folder == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$folder/$platform-$state.rgba')
                .writeAsBytes(bytes!.buffer.asUint8List());
          });
        }

        Finder row(String name) => find.widgetWithText(GcResultRow, name);
        Finder card(int index) =>
            find.widgetWithText(GcChannelCard, _channel(index));
        void focused(int index) {
          expect(
            FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<GcChannelCard>()
                ?.label,
            _channel(index),
          );
          expect(card(index).hitTestable(), findsOneWidget);
        }

        Future<void> wheel(String group, double dx) async {
          final target = row(group);
          await show(target);
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(target),
              scrollDelta: Offset(dx, 0),
            ),
          );
          await tester.pumpAndSettle();
        }

        await choose(find.widgetWithText(GcNavigationItem, 'Search'));
        final field = find.byType(GcTextField);
        await tester.enterText(field, 'NoVa');
        await tester.pumpAndSettle();
        expect(find.byType(GcResultRow), findsNWidgets(4));
        expect(find.text('More results'), findsNothing);
        expect(find.text('Previous results'), findsNothing);
        await wheel('Movies', 1120);
        final movie = find.widgetWithText(GcPosterCard, 'Nova movies 8');
        final movieX = tester.getTopLeft(movie).dx;
        await wheel('Channels', 1710);
        expect(card(0).hitTestable(), findsNothing);
        await wheel('Channels', -1710);
        expect(card(0).hitTestable(), findsOneWidget);
        expect(tester.getTopLeft(movie).dx, movieX);
        final first = tester.getRect(card(0));
        final wrapped = tester.getRect(card(1));
        expect(wrapped.top, first.top);
        expect(wrapped.bottom, first.bottom);
        expect(
          tester.getSize(find.text(_channel(1))).height,
          greaterThan(tester.getSize(find.text(_channel(0))).height),
        );
        await choose(card(0));
        await back();
        focused(0);
        await capture('channels');
        for (var i = 1; i < _count; i++) {
          await key(LogicalKeyboardKey.arrowRight);
          focused(i);
        }
        const last = _count - 1;
        final position = tester.getTopLeft(card(last));
        await key(tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter);
        final timeline = tester.widget<GcTimeline>(find.byType(GcTimeline));
        expect(timeline.rows.single.label, _channel(last));
        await back();
        focused(last);
        expect(tester.getTopLeft(card(last)), position);
        expect(find.text('NoVa'), findsOneWidget);
        expect(tester.getTopLeft(movie).dx, movieX);
        await capture('channel-back');
        for (var i = last - 1; i >= 0; i--) {
          await key(LogicalKeyboardKey.arrowLeft);
          focused(i);
        }
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
        await tester.pumpAndSettle();
        focused(0);
        expect(tester.getSize(card(0)).height, greaterThan(first.height));
        expect(tester.getSize(card(0)).height, tester.getSize(card(1)).height);
        await capture('channels-large');
        await key(LogicalKeyboardKey.arrowDown);
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<GcTile>()
              ?.label,
          startsWith('Nova guide'),
        );
        await key(LogicalKeyboardKey.arrowUp);
        focused(0);
        db.setProtected(LibraryKey(LibraryKind.live, 'g'), enabled: true);
        await tester.pumpAndSettle();
        expect(find.byType(GcChannelCard, skipOffstage: false), findsNothing);
        expect(row('Programmes'), findsNothing);
        expect(row('Movies'), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('Nova 0')), findsNothing);
        db.setProtected(LibraryKey(LibraryKind.live, 'g'), enabled: false);
        await tester.enterText(field, 'Nova 58');
        await tester.pumpAndSettle();
        expect(find.byType(GcChannelCard), findsOneWidget);
        expect(card(last), findsOneWidget);
        expect(network.requests, 0);
        expect(player.commands, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
  }
}
