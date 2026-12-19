import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/account.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:guidecast/main.dart' show GuidecastRoot;
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'home_fixture.dart';

const _login = Login('fixture.invalid', 'synthetic-user', 'synthetic-secret');

NetworkResponse _reply(String body, [int status = 200]) => NetworkResponse(
  status,
  NetworkHeaders({}),
  Stream.value(utf8.encode(body)),
);

NetworkResponse _success(String? action) => _reply(switch (action) {
  null => '{"user_info":{"auth":1,"status":"Active"}}',
  'get_live_categories' ||
  'get_vod_categories' ||
  'get_series_categories' => '[{"category_id":1,"category_name":"Local"}]',
  'get_live_streams' => '[{"stream_id":1,"category_id":1,"name":"Coast TV"}]',
  'get_vod_streams' => '[{"stream_id":2,"category_id":1,"name":"Skyline"}]',
  'get_series' => '[{"series_id":3,"category_id":1,"name":"Summit"}]',
  _ => throw NetworkFailure.offline,
});

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadHomeFonts();
  });

  test('validated account saves, re-reads and publishes all families to SQLite before an offline restart', () async {
    final dir = Directory.systemTemp.createTempSync('first_import_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = FakeVaultStore();
    var calls = 0, writes = 0;
    var offline = false, valid = true;
    store.afterMutation = () async {
      writes++;
    };
    NetworkClient connect(OriginPolicy policy) => ScopedNetworkClient(
      FakeNetworkTransport((request, _) {
        calls++;
        if (offline) throw NetworkFailure.offline;
        final params = request.uri.queryParameters;
        valid =
            valid &&
            request.uri.host == _login.address &&
            params['username'] == _login.username &&
            params['password'] == _login.password &&
            (calls == 1
                ? writes == 0 && params['action'] == null
                : writes == 1 && params['action'] != null);
        return _success(params['action']);
      }),
      policy,
      NetworkLimits(maxRetries: 0),
    );
    for (final restart in [false, true]) {
      final host = AccountHost(dir, openVault: store.open, connect: connect);
      final result = await host.signIn.restore();
      if (!restart) {
        expect(result, isA<NeedsSetup>());
        expect(await host.signIn(_login), isA<SignedIn>());
      } else {
        expect(result, isA<SignedIn>());
      }
      final db = openLocalDatabase('${dir.path}/${host.libraryId}.sqlite');
      final vault = store.open(host.account);
      final client = connect(host.activePolicy);
      final load = ImportCatalogue(
        XtreamCatalogue(db, client, vault, detailedImportErrors: true),
      );
      try {
        final updates = await load().toList();
        expect(updates.where((p) => p.complete), hasLength(restart ? 0 : 3));
        expect(updates.where((p) => p.failure != null), isEmpty);
        expect(Shelf.values.map((s) => load.read(s).items.single.title), [
          'Coast TV',
          'Skyline',
          'Summit',
        ]);
        expect(calls, 7);
        expect(writes, 1);
        expect(valid, isTrue);
      } finally {
        load.cancel();
        client.close();
        vault.close();
        db.close();
        host.close();
      }
      offline = true;
    }
  });

  testWidgets('successful empty TV download has no error and Back opens Home', (
    tester,
  ) async {
    final store = FakeVaultStore();
    final account = VaultAccount.generate();
    final handle = store.open(account);
    await handle.replace(
      ProviderCredentials(
        'https://fixture.invalid',
        _login.username,
        _login.password,
      ),
    );
    handle.close();
    final db = MemoryDatabase();
    var catalogueRequests = 0;
    final transport = FakeNetworkTransport((request, _) {
      if (request.uri.path.endsWith('/xmltv.php')) return _reply('<tv/>');
      if (request.uri.queryParameters['action'] != null) catalogueRequests++;
      return _reply('[]');
    });
    await tester.pumpWidget(
      GcApp(
        tv: true,
        home: SignedInLibrary(
          now: () => homeDate,
          openSession: () => GuidecastSession(
            OriginPolicy(),
            account: account,
            databasePath: 'unused',
            openDatabase: (_) => db,
            openVault: store.open,
            createPlayer: (_) => ScriptedPlayer(),
            connect: (policy) => ScopedNetworkClient(
              transport,
              policy,
              NetworkLimits(maxRetries: 0),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 250 && db.count(LibraryKind.series) == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pumpAndSettle();
    expect(
      find.text('Your provider returned an empty library.'),
      findsOneWidget,
    );
    expect(find.textContaining('No listings'), findsNWidgets(3));
    expect(find.text('Retry download'), findsNothing);
    expect(catalogueRequests, 6);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Explore'), findsOneWidget);
    await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    await tester.pumpAndSettle();
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform confirms sign-in only after save and retries failed sections from the remote',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync('first_import_view_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final store = FakeVaultStore();
        final db = MemoryDatabase();
        final saved = Completer<void>();
        final started = Completer<void>();
        var logins = 0, sessions = 0;
        final actions = <String>[];
        var movieAttempt = 0;
        NetworkClient connect(OriginPolicy policy) => ScopedNetworkClient(
          FakeNetworkTransport((request, _) async {
            if (request.uri.path.endsWith('/xmltv.php')) return _reply('<tv/>');
            final action = request.uri.queryParameters['action'];
            if (action == null) {
              logins++;
              if (logins == 1) return _reply('private-marker', 401);
            } else {
              actions.add(action);
              await started.future;
              if (action == 'get_vod_categories' && ++movieAttempt == 1) {
                return _reply('private-marker', 401);
              }
              if (action == 'get_vod_streams') {
                if (movieAttempt == 2) {
                  return NetworkResponse(
                    200,
                    NetworkHeaders({}),
                    Stream.error(NetworkFailure.interrupted),
                  );
                }
                if (movieAttempt == 3) return _reply('[private-marker');
              }
            }
            return _success(action);
          }),
          policy,
          NetworkLimits(maxRetries: 0),
        );
        final host = AccountHost(dir, openVault: store.open, connect: connect);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GuidecastRoot(
              signIn: host.signIn,
              onClose: host.close,
              now: () => homeDate,
              video: (_) => const GcStatus(message: 'Preview'),
              openSession: () {
                sessions++;
                return GuidecastSession(
                  host.activePolicy,
                  account: host.account,
                  databasePath: 'unused',
                  openDatabase: (_) => db,
                  openVault: store.open,
                  connect: connect,
                  createPlayer: (_) => ScriptedPlayer(),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> capture(String stage) async {
          for (final marker in [
            'private-marker',
            _login.username,
            _login.password,
            _login.address,
          ]) {
            expect(find.textContaining(marker), findsNothing);
          }
          final folder = Platform.environment['GUIDECAST_EVIDENCE'];
          if (folder == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final data = await image.toByteData();
            image.dispose();
            await File('$folder/$platform-import-$stage.rgba.gz')
                .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
          });
        }

        void focused(String label) {
          final focus = FocusManager.instance.primaryFocus!.context!.widget;
          expect(
            find.descendant(
              of: find.byWidget(focus),
              matching: find.text(label),
            ),
            findsOneWidget,
          );
          expect(find.text(label).hitTestable(), findsOneWidget);
        }

        Future<void> until(String message) async {
          for (
            var i = 0;
            i < 250 && find.textContaining(message).evaluate().isEmpty;
            i++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump(const Duration(milliseconds: 1));
          }
          await tester.pumpAndSettle();
          expect(find.textContaining(message), findsOneWidget);
        }

        for (final text in [_login.address, _login.username, _login.password]) {
          tester.testTextInput.enterText(text);
          await tester.pumpAndSettle();
          await key(LogicalKeyboardKey.arrowDown);
        }
        await key(choose);
        expect(find.textContaining('Sign-in rejected'), findsOneWidget);
        expect(find.textContaining('Signed in on this device'), findsNothing);
        store.failure = VaultFailure.failed;
        await key(LogicalKeyboardKey.arrowDown);
        await key(choose);
        expect(find.textContaining('SI305'), findsOneWidget);
        expect(sessions, 0);
        store.failure = null;
        store.afterMutation = () => saved.future;
        await key(choose);
        expect(find.text('Checking your account…'), findsOneWidget);
        expect(find.text('Signed in on this device'), findsNothing);
        expect(sessions, 0);
        store.failure = VaultFailure.denied;
        saved.complete();
        await tester.pumpAndSettle();
        expect(find.text('Signed in on this device'), findsOneWidget);
        expect(
          find.textContaining('Reading your saved login failed'),
          findsOneWidget,
        );
        expect(find.textContaining('LI303'), findsOneWidget);
        expect(find.textContaining('Provider refused'), findsNothing);
        expect(actions, isEmpty);
        focused('Retry download');
        await capture('login-read');
        await key(LogicalKeyboardKey.arrowDown);
        focused('Open Home');
        await key(LogicalKeyboardKey.arrowUp);
        focused('Retry download');
        store.failure = null;
        final writer = db.beginLoad(LibraryKind.live);
        await key(choose);
        expect(find.textContaining('LI231'), findsOneWidget);
        expect(actions, isEmpty);
        await capture('storage');
        writer.rollback();
        await key(choose);
        expect(find.text('Downloading your library…'), findsOneWidget);
        expect(find.textContaining('LI231'), findsNothing);
        await capture('progress');
        started.complete();
        await until('Retry download');
        expect(
          find.textContaining(
            'Movies · Downloading groups failed. Provider refused access.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('LI411'), findsOneWidget);
        expect(actions, hasLength(5));
        focused('Retry download');
        await capture('provider');
        await key(choose);
        await until('LI523');
        expect(find.textContaining('Connection interrupted'), findsOneWidget);
        expect(find.textContaining('LI411'), findsNothing);
        expect(db.count(LibraryKind.movies), isNull);
        focused('Retry download');
        await capture('interrupted');
        await key(choose);
        await until('LI514');
        expect(
          find.textContaining('Movies · Downloading listings failed.'),
          findsOneWidget,
        );
        expect(find.textContaining('LI514'), findsOneWidget);
        expect(find.textContaining('Series · 1 saved'), findsOneWidget);
        expect(db.count(LibraryKind.movies), isNull);
        expect(actions.skip(5), [
          'get_vod_categories',
          'get_vod_streams',
          'get_vod_categories',
          'get_vod_streams',
        ]);
        focused('Retry download');
        await capture('listings');
        await key(choose);
        await until('Your library is ready.');
        expect(actions.skip(9), ['get_vod_categories', 'get_vod_streams']);
        expect(logins, 3);
        expect(sessions, 1);
        expect(find.textContaining('LI514'), findsNothing);
        expect(find.textContaining('Movies · 1 saved'), findsOneWidget);
        focused('Open Home');
        await capture('ready');
        await key(choose);
        expect(find.text('Explore'), findsOneWidget);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
  }
}
