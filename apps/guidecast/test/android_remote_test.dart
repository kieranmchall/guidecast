import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/account.dart';
import 'package:guidecast/main_android.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:protection_application/protection_application.dart';
import 'package:protection_data/protection_data.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:vault_core/vault_core.dart';

import 'android_test_store.dart';
import 'home_fixture.dart' show loadHomeFonts;

const _pin = '0472';

/// Seed through the same vault adapter and database filename used on TV.
/// Use a synthetic platform byte store, network transport and clock.
Future<void> _seed(Directory home, AndroidTestStore store, DateTime now) async {
  final host = AccountHost(home, openVault: store.open);
  final vault = store.open(host.account);
  final library = VaultAccount.generate();
  final db = openLocalDatabase('${home.path}/${library.id}.sqlite');
  final policy = ManageProtection(SecureProtection(db, vault), stop: () {});
  try {
    await vault.replace(
      ProviderCredentials(
        'https://example.invalid',
        'test-viewer',
        'test-only',
        library: library,
      ),
    );
    for (final kind in LibraryKind.values) {
      db.beginSection(kind)
        ..stage([
          GroupRow('a', 'First ${kind.name}'),
          GroupRow('b', 'Last ${kind.name}'),
          ListingRow('1', 'Restricted ${kind.name}', groups: ['a']),
          ListingRow('2', 'Public ${kind.name}', groups: ['b']),
        ])
        ..commit(success: now);
    }
    db.beginGuide(GuideSource.provider)
      ..stage([
        GuideStation('1'),
        GuideInterval('1', now, now.add(const Duration(hours: 1)), 'Programme'),
      ])
      ..commit(now);
    expect(
      await policy.submit(
        (action: Action.setPin, group: null),
        next: _pin,
        confirmation: _pin,
      ),
      Decision.accepted,
    );
    db.setProtected(LibraryKey(LibraryKind.movies, 'a'), enabled: true);
  } finally {
    policy.close();
    db.close();
    vault.close();
    host.close();
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadHomeFonts();
  });

  testWidgets(
    'TV remote opens each editor and relocks a movie group after sleep',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      final home = Directory.systemTemp.createTempSync('tv_remote_');
      addTearDown(() => home.deleteSync(recursive: true));
      final store = AndroidTestStore();
      var now = DateTime.utc(2026, 12, 19, 12);
      await tester.runAsync(() => _seed(home, store, now));
      var requests = 0;
      final app = await androidTvApp(
        applicationDirectory: () async => home,
        openVault: store.open,
        now: () => now,
        connect: (policy) => ScopedNetworkClient(
          FakeNetworkTransport((_, _) {
            requests++;
            throw NetworkFailure.offline;
          }),
          policy,
          NetworkLimits(maxRetries: 0),
        ),
      );
      await tester.pumpWidget(app);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();

      const ok = LogicalKeyboardKey.select;
      const right = LogicalKeyboardKey.arrowRight;
      const down = LogicalKeyboardKey.arrowDown;
      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key, platform: 'android');
        await tester.pumpAndSettle();
      }

      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      void focused(String label) {
        final node = FocusManager.instance.primaryFocus!;
        final target = find.descendant(
          of: find.byWidget(node.context!.widget),
          matching: find.text(label),
        );
        expect(target.hitTestable(), findsOneWidget, reason: label);
      }

      Future<void> capture(String stage) async {
        final directory = Platform.environment['GUIDECAST_EVIDENCE'];
        if (directory == null) return;
        final shot = captureImage(tester.element(find.byType(GcApp)));
        await tester.runAsync(() async {
          final image = await shot;
          try {
            final bytes = await image.toByteData();
            await File('$directory/tv-remote-$stage.rgba')
                .writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }

      focused('Home');
      for (final label in [
        'Live TV',
        'Movies',
        'Series',
        'Search',
        'Settings',
      ]) {
        await key(right);
        focused(label);
      }
      await key(ok);
      focused('Manage groups');
      await capture('settings');
      await key(ok);
      await capture('chooser');
      for (final (label, group) in [
        ('Live TV', 'live'),
        ('Movies', 'movies'),
        ('Series', 'series'),
      ]) {
        if (group != 'live') await key(right);
        focused(label);
        await key(ok);
        expect(find.text('Manage $label'), findsOneWidget);
        expect(find.text('Editing First $group'), findsOneWidget);
        await key(right);
        focused('Hide group');
        await capture('editor-$group');
        await back();
        focused(label);
      }
      await back();
      focused('Manage groups');
      await back();
      focused('Home');
      await key(right);
      await key(right);
      focused('Movies');
      await key(ok);
      focused('All visible');
      expect(find.text('Restricted movies'), findsNothing);
      expect(find.text('Public movies'), findsOneWidget);
      // Holding Down traverses both rows without activating the protected one.
      await tester.sendKeyDownEvent(down, platform: 'android');
      await tester.sendKeyRepeatEvent(down, platform: 'android');
      await tester.sendKeyUpEvent(down, platform: 'android');
      await tester.pumpAndSettle();
      focused('Last movies');
      expect(find.text('Current PIN'), findsNothing);
      await key(LogicalKeyboardKey.arrowUp);
      focused('First movies');
      await capture('locked');
      await key(ok);
      expect(find.text('Current PIN'), findsOneWidget);
      await back();
      expect(find.text('Restricted movies'), findsNothing);
      focused('All visible');
      await key(down);
      await key(ok);
      await key(ok);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      tester.testTextInput.enterText(_pin);
      await tester.pump();
      await key(down);
      focused('Unlock group');
      await key(ok);
      for (
        var i = 0;
        i < 300 && find.text('Checking secure storage…').evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
      }
      expect(find.text('Restricted movies'), findsOneWidget);
      // Android can suspend the process without delivering a Dart timer.
      // Change only the injected clock so resume must recheck elapsed time.
      void sleep(Duration elapsed) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        now = now.add(elapsed);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }

      sleep(const Duration(minutes: 4, seconds: 59));
      await tester.pumpAndSettle();
      expect(find.text('Restricted movies'), findsOneWidget);
      sleep(const Duration(minutes: 5));
      await tester.pump();
      expect(find.text('Restricted movies'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('Restricted movies'), findsNothing);
      expect(find.text('Current PIN'), findsNothing);
      focused('All visible');
      await capture('relocked');
      await key(down);
      focused('First movies');
      await key(ok);
      expect(find.text('Current PIN'), findsOneWidget);
      expect(find.text('Restricted movies'), findsNothing);
      await back();
      focused('All visible');
      await key(ok);
      expect(find.text('Public movies'), findsOneWidget);
      expect(find.text('Restricted movies'), findsNothing);
      expect(requests, 0);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      await tester.pumpAndSettle();
    },
  );
}
