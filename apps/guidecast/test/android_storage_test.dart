import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, MethodCall, MethodChannel, PlatformException;
import 'package:flutter/widgets.dart' show AppLifecycleState, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/account.dart';
import 'package:guidecast/android_storage.dart';
import 'package:guidecast/main.dart' show GuidecastRoot;
import 'package:guidecast/main_android.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_presentation/playback_presentation.dart';
import 'package:player_core/player_core.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('guidecast.android/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  group('offline restore', () => _restoreTests(channel));
  const marker = 'injected-private-marker';
  PlatformException failure(String code) =>
      PlatformException(code: code, message: marker, details: marker);

  void handle(Future<Object?> Function(MethodCall) callback) {
    messenger.setMockMethodCallHandler(channel, callback);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  Directory privateHome() {
    final parent = Directory.systemTemp.createTempSync('tv_test_');
    addTearDown(() => parent.deleteSync(recursive: true));
    return Directory('${parent.path}/no_backup/guidecast')
      ..createSync(recursive: true);
  }

  test(
    'the host channel preserves a scoped login and strips native errors',
    () async {
      final account = VaultAccount.generate();
      Uint8List? record;
      String? reason;
      handle((call) async {
        if (reason != null) throw failure(reason);
        final request = call.arguments as Map<Object?, Object?>;
        expect(request['account'] == account.id, isTrue);
        expect(request['slot'], 'login');
        if (call.method == 'replace') {
          record = request['record'] as Uint8List;
          return Uint8List(0);
        }
        return record;
      });
      final vault = openAndroidVault(account);
      addTearDown(vault.close);
      final library = VaultAccount.generate();
      await vault.replace(
        ProviderCredentials(
          'https://example.invalid',
          'viewer',
          marker,
          library: library,
        ),
      );
      final login = await vault.read(VaultKey.login);
      expect(
        login.library?.id == library.id && login.password == marker,
        isTrue,
      );
      for (final entry in {
        'missing': VaultFailure.missing,
        'denied': VaultFailure.denied,
        'inaccessible': VaultFailure.inaccessible,
        'invalid': VaultFailure.invalid,
        'cleanupRequired': VaultFailure.cleanupRequired,
        'failed': VaultFailure.failed,
        marker: VaultFailure.failed,
      }.entries) {
        reason = entry.key;
        await expectLater(vault.read(VaultKey.login), throwsA(entry.value));
      }
      reason = 'missing';
      await expectLater(vault.replace(login), throwsA(VaultFailure.failed));
      reason = 'denied';
      await expectLater(vault.clear(), throwsA(VaultFailure.cleanupRequired));
      reason = null;
      await expectLater(
        vault.read(VaultKey.login),
        throwsA(VaultFailure.cleanupRequired),
      );
    },
  );

  test('a running read cannot leak a credential after close', () async {
    final started = Completer<void>();
    final reply = Completer<Uint8List>();
    handle((_) {
      started.complete();
      return reply.future;
    });
    final vault = openAndroidVault(VaultAccount.generate());
    final pending = vault.read(VaultKey.guide);
    await started.future;
    vault.close();
    reply.complete(
      Uint8List.fromList('["https://example.invalid/$marker"]'.codeUnits),
    );
    await expectLater(pending, throwsA(VaultFailure.closed));
  });

  for (final entry in {
    'denied': ('TV101', 'Unlock this TV profile'),
    'outside': ('TV102', 'Restart your TV'),
    'corrupt': ('TV103', 'request help'),
    'file': ('TV104', 'Check available TV storage'),
    marker: ('TV105', 'Reopen the app'),
  }.entries) {
    testWidgets('startup recovers safely with ${entry.value.$1}', (
      tester,
    ) async {
      final home = privateHome();
      final id = '${home.path}/account.id';
      if (entry.key == 'corrupt') File(id).writeAsStringSync(marker);
      if (entry.key == 'file') Directory(id).createSync();
      handle(
        (_) async => switch (entry.key) {
          'outside' => home.parent.path,
          'file' || 'corrupt' => home.path,
          _ => throw failure(entry.key),
        },
      );
      await tester.pumpWidget(await androidTvApp());
      await tester.pumpAndSettle();
      expect(find.textContaining(entry.value.$1), findsOneWidget);
      expect(find.textContaining(entry.value.$2), findsOneWidget);
      expect(find.textContaining(marker), findsNothing);
      expect(find.byType(GcPasswordField), findsNothing);
    });
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  Future<void> visitField(
    WidgetTester tester,
    int index, {
    String? expected,
    String? edit,
  }) async {
    final focus = index < 2
        ? tester
              .widget<GcTextField>(find.byType(GcTextField).at(index))
              .focusNode!
        : tester
              .widget<GcPasswordField>(find.byType(GcPasswordField))
              .focusNode!;
    expect(focus.hasFocus, isTrue, reason: 'Field $index focus');
    await key(tester, LogicalKeyboardKey.select);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    // Compare what the editor actually sent the IME, never the page's draft.
    // A failed expectation must not print the field contents.
    if (expected != null) {
      expect(
        tester.testTextInput.editingState?['text'] == expected,
        isTrue,
        reason: 'Field $index retained its draft',
      );
    }
    if (edit != null) {
      tester.testTextInput.enterText(edit);
      await tester.pump();
    }
    await key(tester, LogicalKeyboardKey.arrowDown);
  }

  void tv(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.reset);
  }

  testWidgets('TV setup declines live and movie playback before media lookup', (
    tester,
  ) async {
    tv(tester);
    var requests = 0, reads = 0, resolutions = 0, focusCalls = 0;
    const focus = MethodChannel('guidecast.android/focus');
    messenger.setMockMethodCallHandler(focus, (_) async {
      focusCalls++;
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(focus, null));
    final home = privateHome();
    final server = (await tester.runAsync(() async {
      final listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      listener.listen((request) {
        requests++;
        request.response.close();
      });
      return listener;
    }))!;
    addTearDown(() => server.close(force: true));
    handle((call) async {
      if (call.method == 'directory') return home.path;
      if (call.method != 'read') throw failure('failed');
      reads++;
      return utf8.encode(
        jsonEncode(['http://127.0.0.1:${server.port}', 'viewer', marker]),
      );
    });
    final root = (await androidTvApp()).home as GuidecastRoot;
    addTearDown(root.onClose);
    expect(await tester.runAsync(root.signIn.restore), isA<SignedIn>());
    final session = root.openSession!();
    addTearDown(session.close);
    expect(reads, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await expectLater(
      session.player.open(MediaKind.live, (_) async {
        resolutions++;
        throw PlayerFailure.source;
      }),
      throwsA(PlayerFailure.cancelled),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    for (final kind in MediaKind.values) {
      await expectLater(
        session.player.open(kind, (_) async {
          resolutions++;
          throw PlayerFailure.source;
        }),
        throwsA(PlayerFailure.videoOutput),
      );
    }
    session.database.beginSection(LibraryKind.live)
      ..stage([ListingRow('1', 'Station')])
      ..commit();
    session.database.beginSection(LibraryKind.movies)
      ..stage([ListingRow('2', 'Movie', format: 'mp4')])
      ..commit();
    await tester.pumpWidget(
      GcApp(
        tv: true,
        home: LiveBrowser(
          session: session.playback,
          surface: root.video!,
          openSettings: () {},
          channels: (select, _) => GcPage(
            title: 'Library',
            body: GcButton(
              label: 'Station',
              autofocus: true,
              onPressed: () => select('1', 'Station'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> verifyAndReturn() async {
      expect(find.textContaining('VIDEO-OUTPUT'), findsOneWidget);
      expect(find.textContaining('Press Back to browse'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Library'), findsOneWidget);
      expect(find.textContaining('VIDEO-OUTPUT'), findsNothing);
    }

    await key(tester, LogicalKeyboardKey.select);
    await verifyAndReturn();
    session.playback.stop();
    final watch = WatchOnDemand(
      XtreamOnDemandSession(
        session.player,
        session.database,
        session.vault,
        session.origins,
      ),
    );
    final closed = showOnDemand(
      tester.element(find.byType(GcPage)),
      watch,
      const OnDemandTarget('2', 'Movie', format: 'mp4'),
      root.video!,
      () => true,
    );
    await tester.pumpAndSettle();
    await verifyAndReturn();
    await closed;
    expect(resolutions, 0);
    expect(focusCalls, 0);
    expect(reads, 1, reason: 'Only the initial offline account restoration');
    expect(requests, 0);
  });

  testWidgets('TV setup uses system text input, Down, Select and native Back', (
    tester,
  ) async {
    final home = privateHome();
    var writes = 0;
    handle((call) async {
      if (call.method == 'directory') return home.path;
      if (call.method == 'read') throw failure('missing');
      writes++;
      return Uint8List(0);
    });
    tv(tester);
    await tester.pumpWidget(await androidTvApp());
    // Earlier non-widget calls may own the serialized transport's last Future.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(
      find.text('Sign in to Guidecast'),
      findsOneWidget,
      reason: find.text('Opening your account…').evaluate().isEmpty
          ? 'Unexpected recovery page'
          : 'Pending account restore',
    );
    const draft = ['http://example.invalid', 'viewer', marker];
    for (final (index, value) in draft.indexed) {
      await visitField(tester, index, edit: value);
    }
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('Use an insecure connection?'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Sign in to Guidecast'), findsOneWidget);
    expect(find.text('Use an insecure connection?'), findsNothing);
    for (final (index, value) in draft.indexed) {
      await visitField(tester, index, expected: value);
    }
    expect(writes, 0);
  });

  testWidgets('TV retry after a delayed rejection uses the edited draft', (
    tester,
  ) async {
    const draft = ['https://example.invalid/base', 'viewer', marker];
    const corrected = 'synthetic-correction';
    final release = Completer<void>();
    final matched = <bool>[];
    final host = AccountHost(
      privateHome(),
      openVault: FakeVaultStore().open,
      connect: (policy) => ScopedNetworkClient(
        FakeNetworkTransport((request, _) async {
          final uri = request.uri;
          matched.add(
            uri.origin + uri.path == '${draft.first}/player_api.php' &&
                uri.queryParameters['username'] == draft[1] &&
                uri.queryParameters['password'] ==
                    (matched.isEmpty ? marker : corrected),
          );
          await release.future;
          return NetworkResponse(401, NetworkHeaders({}), const Stream.empty());
        }),
        policy,
        NetworkLimits(),
      ),
    );
    tv(tester);
    await tester.pumpWidget(
      GcApp(
        tv: true,
        home: GuidecastRoot(signIn: host.signIn, onClose: host.close),
      ),
    );
    await tester.pumpAndSettle();
    for (final (index, value) in draft.indexed) {
      await visitField(tester, index, edit: value);
    }
    await key(tester, LogicalKeyboardKey.select);
    expect(matched, [true]);
    expect(find.text('Checking your account…'), findsOneWidget);
    expect(
      tester.widget<GcPasswordField>(find.byType(GcPasswordField)).onChanged,
      isNull,
    );
    release.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('Sign-in rejected'), findsOneWidget);
    expect(
      tester
          .widget<GcPasswordField>(find.byType(GcPasswordField))
          .focusNode!
          .hasFocus,
      isTrue,
    );
    await key(tester, LogicalKeyboardKey.arrowUp);
    await key(tester, LogicalKeyboardKey.arrowUp);
    for (final (index, value) in draft.indexed) {
      await visitField(
        tester,
        index,
        expected: value,
        edit: index == 2 ? corrected : null,
      );
    }
    await key(tester, LogicalKeyboardKey.select);
    expect(matched, [true, true]);
    expect(find.textContaining('Sign-in rejected'), findsOneWidget);
  });
}

void _restoreTests(MethodChannel channel) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const marker = 'synthetic-private-detail';
  late Directory home;
  late Uint8List? saved;
  late int requests, writes;
  String? fault;
  setUp(() {
    home = Directory.systemTemp.createTempSync('tv_restore_');
    requests = writes = 0;
    saved = null;
    fault = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>;
      expect(args['slot'] == 'login', isTrue);
      if (fault == 'reply') return marker;
      if (fault case final code?) {
        throw PlatformException(code: code, message: marker, details: marker);
      }
      if (call.method == 'replace') {
        writes++;
        saved = Uint8List.fromList(args['record'] as Uint8List);
        return Uint8List(0);
      }
      expect(call.method, 'read');
      if (saved == null) throw PlatformException(code: 'missing');
      return saved;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    home.deleteSync(recursive: true);
  });

  // The mock method handler normally makes mutable copies. Exercise the
  // engine's read-only reply contract explicitly at the transport boundary.
  CredentialVault readOnlyVault(VaultAccount account) =>
      createAndroidVault(account, (action, id, slot, record) async {
        expect(slot, 'login');
        if (action == 'replace') {
          writes++;
          saved = Uint8List.fromList(record!);
          return Uint8List(0).asUnmodifiableView();
        }
        expect(action, 'read');
        return (saved ?? (throw VaultFailure.missing)).asUnmodifiableView();
      });

  AccountHost open({bool immutable = false}) {
    final host = AccountHost(
      home,
      openVault: immutable ? readOnlyVault : openAndroidVault,
      connect: (policy) => ScopedNetworkClient(
        FakeNetworkTransport((_, _) {
          requests++;
          return NetworkResponse(
            200,
            NetworkHeaders({}),
            Stream.value(
              utf8.encode('{"user_info":{"status":"Active","auth":1}}'),
            ),
          );
        }),
        policy,
        NetworkLimits(maxRetries: 0),
      ),
    );
    addTearDown(host.close);
    return host;
  }

  const login = Login('https://example.invalid', 'viewer', marker);

  test('read-only channel reply restores a valid record offline', () async {
    saved = utf8.encode(jsonEncode([login.address, login.username, marker]));
    final result = await open(immutable: true).signIn.restore();
    expect(result is SignInFailed ? result.storage?.code : null, isNull);
    expect(result, isA<SignedIn>());
    expect(requests, 0);
  });

  test(
    'read-only save reply and immediate read survive offline reopen',
    () async {
      final first = open(immutable: true);
      expect(await first.signIn.restore(), isA<NeedsSetup>());
      expect(await first.signIn(login), isA<SignedIn>());
      final account = first.account;
      final library = first.libraryId;
      final vault = readOnlyVault(account);
      addTearDown(vault.close);
      expect((await vault.read(VaultKey.login)).library?.id == library, isTrue);
      // Simulate a first import failing after staging its first page.
      final path = '${home.path}/$library.sqlite';
      final database = openLocalDatabase(path);
      database.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Uncommitted')])
        ..rollback();
      database.close();
      first.close();
      final next = open(immutable: true);
      expect(await next.signIn.restore(), isA<SignedIn>());
      expect(
        next.account.id == account.id && next.libraryId == library,
        isTrue,
      );
      final reopened = openLocalDatabase(path);
      addTearDown(reopened.close);
      expect(reopened.count(LibraryKind.movies), isNull);
      expect((requests, writes), (1, 1));
    },
  );

  test('recover original login after each redacted restore failure', () async {
    final first = open();
    expect(await first.signIn(login), isA<SignedIn>());
    final library = first.libraryId;
    first.close();
    final host = open();
    for (final entry in {
      'reply': 'SI111',
      'fileAccess': 'SI112',
      'fileDenied': 'SI113',
      'fileRead': 'SI114',
      'envelope': 'SI116',
      'keyMissing': 'SI117',
      'keyDenied': 'SI118',
      'keyAccess': 'SI119',
      'authentication': 'SI121',
      'decrypt': 'SI122',
      'failed': 'SI105',
      marker: 'SI105',
    }.entries) {
      fault = entry.key;
      final failure = await host.signIn.restore() as SignInFailed;
      expect(failure.storage?.code, entry.value);
      expect(failure.storage.toString(), isNot(contains(marker)));
      fault = null;
      expect(await host.signIn.restore(), isA<SignedIn>());
      expect(host.libraryId == library, isTrue);
    }
    messenger.setMockMethodCallHandler(channel, null);
    final disconnected = await host.signIn.restore() as SignInFailed;
    expect(disconnected.storage?.code, 'SI110');
  });

  test(
    'damaged data or a missing reply during recovery cannot replace the login',
    () async {
      final host = open();
      expect(await host.signIn(login), isA<SignedIn>());
      final library = host.libraryId;
      final original = saved;
      saved = Uint8List.fromList([255]);
      final corrupt = await host.signIn.restore() as SignInFailed;
      expect(corrupt.storage?.code, 'SI124');
      saved = null;
      final missing = await host.signIn.restore() as SignInFailed;
      expect(missing.storage?.code, 'SI104');
      saved = original;
      expect(await host.signIn.restore(), isA<SignedIn>());
      expect(host.libraryId == library, isTrue);
      expect((requests, writes), (1, 1));
    },
  );

  test('failed saves never become authenticated sessions', () async {
    final host = open();
    for (final entry in {
      'fileWrite': 'SI315',
      'keyCreate': 'SI320',
      'encrypt': 'SI323',
      'fileDenied': 'SI313',
      'failed': 'SI305',
    }.entries) {
      fault = entry.key;
      final result = await host.signIn(login) as SignInFailed;
      expect(result.storage?.code, entry.value);
      expect(result.storage.toString(), isNot(contains(marker)));
      expect(saved, isNull);
    }
    expect(writes, 0);
  });
}
