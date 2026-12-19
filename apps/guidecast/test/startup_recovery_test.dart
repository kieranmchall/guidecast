import 'dart:convert';
import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/account.dart';
import 'package:guidecast/main.dart';
import 'package:navigation_presentation/navigation_presentation.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'home_fixture.dart' show loadHomeFonts;

final class _Uncleared implements CredentialVault {
  _Uncleared(this.inner);
  final CredentialVault inner;

  @override
  Future<void> clear() async {}
  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) => inner.read(key);
  @override
  Future<void> delete(VaultKey<VaultSecret> key) => inner.delete(key);
  @override
  Future<void> replace(VaultSecret candidate) => inner.replace(candidate);
  @override
  void close() => inner.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);
  late Directory home;
  late FakeVaultStore store;
  late int requests;
  AccountHost open({bool ignoreClear = false}) {
    final host = AccountHost(
      home,
      openVault: (id) =>
          ignoreClear ? _Uncleared(store.open(id)) : store.open(id),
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

  setUp(() {
    home = Directory.systemTemp.createTempSync('startup-test-');
    addTearDown(() => home.deleteSync(recursive: true));
    store = FakeVaultStore();
    requests = 0;
  });

  test('stale sign-out cannot clear an active or replaced account', () async {
    final host = open();
    final vault = store.open(host.account);
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://example.invalid', 'fixture', 'test-only'),
    );
    expect(
      (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
      'SR110',
    );
    expect(await host.signIn.restore(), isA<SignedIn>());
    expect(
      (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
      'SR110',
    );
    store.failure = VaultFailure.failed;
    expect(await host.signIn.restore(), isA<SignInFailed>());
    store.failure = null;
    File('${home.path}/account.id')
        .writeAsStringSync(VaultAccount.generate().id);
    expect(
      (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
      'SR23',
    );
    await vault.read(VaultKey.login);
    expect(requests, 0);
  });

  test(
    'a pending wipe cannot switch installations or skip an unsafe entry',
    () async {
      final host = open();
      final marker = File(
        '${home.path}/${VaultAccount.generate().id}.signout.pending',
      );
      marker.createSync();
      expect((await host.signIn.restore() as ResetBlocked).code, 'SR13');
      expect(
        (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
        'SR13',
      );
      expect(marker.existsSync(), isTrue);
      expect(requests, 0);
    },
  );

  test(
    'a missing login after SI105 cannot be treated as a fresh install',
    () async {
      final host = open();
      store.failure = VaultFailure.failed;
      expect(
        (await host.signIn.restore() as SignInFailed).storage?.code,
        'SI105',
      );
      store.failure = null;
      expect(
        (await host.signIn.restore() as SignInFailed).storage?.code,
        'SI104',
      );
      expect(requests, 0);
    },
  );

  test(
    'an acknowledged but incomplete clear blocks setup after restart',
    () async {
      final host = open(ignoreClear: true);
      final vault = store.open(host.account);
      addTearDown(vault.close);
      await vault.replace(GuideAddress('https://example.invalid/guide'));
      store.failure = VaultFailure.invalid;
      expect(await host.signIn.restore(), isA<SignInFailed>());
      store.failure = null;
      expect(
        (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
        'SR57',
      );
      final next = open();
      expect((await next.signIn.restore() as ResetBlocked).code, 'SR00');
      expect(
        await next.signIn(
          const Login('example.invalid', 'viewer', 'test-only'),
        ),
        isA<ResetBlocked>(),
      );
      expect(requests, 0);
      expect(await next.signIn.eraseAfterConfirmation(), isA<NeedsSetup>());
      await expectLater(
        vault.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
    },
  );

  test(
    'an unexpected library directory is never traversed or silently skipped',
    () async {
      final host = open();
      final obstruction = Directory('${home.path}/${host.account.id}.sqlite')
        ..createSync();
      final keep = File('${obstruction.path}/keep')
        ..writeAsStringSync('synthetic');
      store.failure = VaultFailure.invalid;
      expect(await host.signIn.restore(), isA<SignInFailed>());
      store.failure = null;
      expect(
        (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
        'SR33',
      );
      expect(keep.existsSync(), isTrue);
      expect(await open().signIn.restore(), isA<ResetBlocked>());
      expect(requests, 0);
    },
  );

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform unreadable startup login, cancellation, interrupted reset and fresh sign-in',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final seed = open();
        final vault = store.open(seed.account);
        addTearDown(vault.close);
        final id = VaultAccount.generate();
        await vault.replace(
          ProviderCredentials(
            'https://example.invalid',
            'fixture',
            'test-only',
            library: id,
          ),
        );
        await vault.replace(GuideAddress('https://example.invalid/guide'));
        await vault.replace(
          PinVerifier(
            base64Encode(List.filled(16, 1)),
            base64Encode(List.filled(32, 2)),
            600000,
          ),
        );
        final path = '${home.path}/${id.id}.sqlite';
        final file = File(path);
        final key = ProgressKey.movie('1');
        final group = LibraryKey(LibraryKind.movies, 'private');
        void publish(LocalDatabase db) {
          db.beginSection(LibraryKind.movies)
            ..stage([
              GroupRow(group.id, 'Protected'),
              ListingRow('1', 'Hidden fixture', groups: [group.id]),
            ])
            ..commit();
        }

        final db = openLocalDatabase(path);
        publish(db);
        db.setProtected(group, enabled: true);
        db.save(key.listing, enabled: true);
        db.progress.markWatched(key, DateTime.utc(2026));
        db.close();
        final sidecars = [
          for (final suffix in ['-wal', '-shm', '-journal'])
            File('$path$suffix')..writeAsStringSync('fixture'),
        ];
        final other = File('${home.path}/keep.sqlite')
          ..writeAsStringSync('other');
        final install = File('${home.path}/${seed.account.id}.sqlite')
          ..writeAsStringSync('legacy');
        final original = file.readAsBytesSync();
        store.failure = VaultFailure.failed;

        Future<void> show(AccountHost host) async {
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: GuidecastRoot(signIn: host.signIn, onClose: host.close),
            ),
          );
          await tester.pumpAndSettle();
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
          expect(find.text('Hidden fixture'), findsNothing);
        }

        Future<void> capture(String state) async {
          final dir = Platform.environment['GUIDECAST_EVIDENCE'];
          if (dir == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = (await image.toByteData())!.buffer.asUint8List();
            image.dispose();
            await File('$dir/$platform-$state.rgba.gz')
                .writeAsBytes(gzip.encode(bytes));
          });
        }

        final activate = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        final next = tv ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.tab;
        final initial = open();
        await show(initial);
        expect(find.textContaining('SI105'), findsOneWidget);
        await press(activate);
        expect(find.textContaining('SI105'), findsOneWidget);
        await press(next);
        await capture('recovery');
        await press(activate);
        expect(find.text('Erase and sign out'), findsOneWidget);
        await capture('confirm');
        // Select on the default action must cancel.
        await press(activate);
        expect(find.textContaining('SI105'), findsOneWidget);
        await press(next);
        await press(activate);
        await press(next);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.textContaining('SI105'), findsOneWidget);
        expect(file.readAsBytesSync(), original);
        expect(install.existsSync(), isTrue);
        store.failure = null;
        expect((await vault.read(VaultKey.login)).library?.id == id.id, isTrue);
        await vault.read(VaultKey.verifier);
        store.failure = VaultFailure.inaccessible;
        await press(next);
        await press(activate);
        await press(next);
        await press(activate);
        expect(find.textContaining('SR47'), findsOneWidget);
        await capture('failed');
        expect(find.byType(GcPasswordField), findsNothing);
        expect(file.existsSync(), isFalse);
        expect(install.existsSync(), isFalse);
        expect(sidecars.every((f) => !f.existsSync()), isTrue);
        expect(other.existsSync(), isTrue);
        expect(() => initial.activePolicy, throwsA(SignInFailure.storage));

        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        final restarted = open();
        store.failure = null;
        await show(restarted);
        expect(find.textContaining('SR00'), findsOneWidget);
        expect(find.byType(GcPasswordField), findsNothing);
        await capture('resume');
        await press(activate);
        await press(activate);
        expect(find.textContaining('SR00'), findsOneWidget);
        await press(activate);
        await press(next);
        await press(activate);
        expect(find.text('Sign in to Guidecast'), findsOneWidget);
        expect(requests, 0);
        for (final slot in [
          VaultKey.login,
          VaultKey.verifier,
          VaultKey.guide,
        ]) {
          await expectLater(vault.read(slot), throwsA(VaultFailure.missing));
        }
        await tester.enterText(
          find.byType(GcTextField).first,
          'https://example.invalid',
        );
        await tester.enterText(find.byType(GcTextField).last, 'new-viewer');
        await tester.enterText(find.byType(GcPasswordField), 'test-only');
        await tester.pumpAndSettle();
        await press(next);
        await press(activate);
        expect(requests, 1);
        expect(find.byType(GuidecastNavigation), findsOneWidget);
        expect(restarted.libraryId == id.id, isFalse);
        final fresh = openLocalDatabase(
          '${home.path}/${restarted.libraryId}.sqlite',
        );
        addTearDown(fresh.close);
        publish(fresh);
        expect(fresh.groupAccess(group), GroupAccess.normal);
        expect(fresh.isSaved(key.listing), isFalse);
        expect(fresh.progress.read(key), isNull);
      },
    );
  }
}
