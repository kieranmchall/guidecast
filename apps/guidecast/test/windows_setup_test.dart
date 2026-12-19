import 'dart:convert';
import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:database_core/database_core.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_domain/guide_domain.dart' show GuideFailure;
import 'package:guidecast/main_windows.dart' hide main;
import 'package:library_domain/search.dart';
import 'package:protection_application/protection_application.dart';
import 'package:protection_data/protection_data.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/windows_vault.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  test('Windows startup guidance is stable and excludes raw errors', () {
    for (final entry in <Object, String>{
      WindowsStartup.unsupported: 'W101',
      WindowsStartup.profile: 'W102',
      WindowsStartup.busy: 'W103',
      const PathAccessException('private-marker', OSError()): 'W104',
      VaultFailure.invalid: 'W105',
      const FileSystemException('private-marker'): 'W106',
      StateError('private-marker'): 'W107',
    }.entries) {
      final result = windowsStartupFailure(entry.key);
      expect(result.code, entry.value);
      expect(result.guidance, isNotEmpty);
      expect(result.guidance, isNot(contains('private-marker')));
    }
  });

  test('runner reports the failed step and cause without raw values', () {
    final folder = Directory.systemTemp;
    expect(windowsProfile(['profile', folder.path]).path, folder.path);
    for (final example in <List<String>, (String, String)>{
      ['failure', 'profile', 'missing']: ('W102P', 'original Windows profile'),
      ['failure', 'directory', 'denied']: ('W104D', 'Check access'),
      ['failure', 'directory', 'full']: ('W109D', 'Free up space'),
      ['failure', 'inspect', 'invalid']: ('W108I', 'original local folder'),
      ['failure', 'lock', 'busy']: ('W103L', 'Close the other'),
      ['failure', 'lock', 'io']: ('W110L', 'Check the drive'),
      ['failure', 'vault', 'missing']: ('W111V', 'Reinstall'),
      ['failure', 'database', 'invalid']: ('W112B', 'x64'),
      ['failure', 'vault', 'denied']: ('W113V', 'permissions'),
      ['failure', 'database', 'private-marker']: ('W114B', 'Repair'),
      ['failure', 'lock', 'private-marker']: ('W107L', 'Restart the app'),
      ['failure', 'private-marker', 'denied']: ('W107', 'Restart the app'),
      ['profile', 'private-marker']: ('W108P', 'original local folder'),
      ['private-marker']: ('W107', 'Restart the app'),
    }.entries) {
      try {
        windowsProfile(example.key);
        fail('A failed startup must not open the profile');
      } on WindowsStartupIssue catch (error) {
        final issue = windowsStartupFailure(error);
        expect(issue.code, example.value.$1);
        expect(issue.guidance, contains(example.value.$2));
        expect(
          '${issue.guidance} ${issue.code}',
          isNot(contains('private-marker')),
        );
      }
    }
  });

  test('denied restore withholds the existing library until retry', () async {
    final root = Directory.systemTemp.createTempSync('guidecast-denied-');
    addTearDown(() => root.deleteSync(recursive: true));
    final store = FakeVaultStore();
    final app = WindowsInstallation(root, openVault: store.open);
    addTearDown(app.host.close);
    final vault = store.open(app.host.account);
    addTearDown(vault.close);
    await vault.replace(ProviderCredentials('https://test.invalid', 'a', 'b'));
    store.failure = VaultFailure.denied;
    final result = await app.host.signIn.restore() as SignInFailed;
    expect(result.reason, SignInFailure.accessDenied);
    expect(app.openSession, throwsA(SignInFailure.storage));
    store.failure = null;
    expect(await app.host.signIn.restore(), isA<SignedIn>());
  });

  for (final native in [false, if (Platform.isWindows) true]) {
    test(
      'Windows setup, offline upgrade, PIN and reset (native vault $native)',
      () async {
        final parent = Directory.systemTemp.createTempSync('guidecast-local-');
        addTearDown(() => parent.deleteSync(recursive: true));
        final folder = Directory('${parent.path}/Test User é/Guidecast');
        final open = native
            ? createWindowsCredentialVault
            : FakeVaultStore().open;
        WindowsInstallation launch(Directory root) {
          final app = WindowsInstallation(root, openVault: open);
          addTearDown(app.host.close);
          return app;
        }

        final initial = launch(folder);
        final account = initial.host.account;
        addTearDown(() async {
          final cleanup = open(account);
          try {
            await cleanup.clear();
          } finally {
            cleanup.close();
          }
        });
        expect(await initial.host.signIn.restore(), isA<NeedsSetup>());
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final origin = 'http://127.0.0.1:${server.port}';
        server.listen((request) async {
          request.response.write(
            switch (request.uri.queryParameters['action']) {
              null => '{"user_info":{"status":"Active","auth":1}}',
              'get_live_categories' ||
              'get_vod_categories' ||
              'get_series_categories' =>
                '[{"category_id":"7","category_name":"Test group"}]',
              'get_live_streams' || 'get_vod_streams' =>
                '[{"stream_id":"8","name":"Test item","category_id":"7"}]',
              'get_series' =>
                '[{"series_id":"8","name":"Test item","category_id":"7"}]',
              _ => '[]',
            },
          );
          await request.response.close();
        });
        final login = Login(origin, 'local-test-user', 'local-test-password');
        expect(await initial.host.signIn(login), isA<NeedsConsent>());
        expect(
          await initial.host.signIn(login, approvedOrigin: origin),
          isA<SignedIn>(),
        );
        final library = initial.host.libraryId;
        final session = initial.openSession();
        addTearDown(session.close);
        final importer = ImportCatalogue(
          XtreamCatalogue(session.database, session.network, session.vault),
        );
        final results = await importer().toList();
        expect(results.where((step) => step.complete), hasLength(3));
        importer.cancel();
        await server.close(force: true);

        final favourite = LibraryKey(LibraryKind.live, '8');
        session.database.save(favourite, enabled: true);
        final address = GuideAddress(
          'https://test.invalid/synthetic-guide-key/${'a' * 5000}',
        );
        await session.vault.replace(address);
        final imported = DateTime.utc(2026);
        session.database.beginGuide(GuideSource.extra)
          ..stage([
            GuideStation('test'),
            GuideInterval(
              'test',
              imported,
              imported.add(const Duration(hours: 1)),
              'Show',
            ),
          ])
          ..commit(imported);
        const group = (family: Family.movies, id: '7');
        final policy = SecureProtection(session.database, session.vault);
        expect(await policy.replace('0359', current: () => true), isTrue);
        policy.protect(group, enabled: true);
        session.close();
        initial.host.close();
        expect(File('${folder.path}/$library.sqlite').existsSync(), isTrue);
        for (final file in folder.listSync().whereType<File>()) {
          final contents = latin1.decode(file.readAsBytesSync());
          for (final secret in [
            origin,
            'local-test-user',
            'local-test-password',
            'synthetic-guide-key',
          ]) {
            expect(contents.contains(secret), isFalse);
          }
        }

        final other = launch(Directory('${parent.path}/Other User/Guidecast'));
        expect(await other.host.signIn.restore(), isA<NeedsSetup>());
        expect(other.host.account.id == account.id, isFalse);
        final upgrade = launch(folder);
        expect(await upgrade.host.signIn.restore(), isA<SignedIn>());
        expect(upgrade.host.account.id == account.id, isTrue);
        expect(upgrade.host.libraryId == library, isTrue);
        final restored = upgrade.openSession();
        addTearDown(restored.close);
        final db = restored.database;
        expect(db.isSaved(favourite), isTrue);
        expect(db.count(LibraryKind.live), 1);
        // A failed database mutation must restore the multi-record URL.
        final guide = ExtraGuide(db, restored.network, restored.vault);
        addTearDown(guide.cancel);
        final busy = db.beginGuide(GuideSource.provider);
        await expectLater(guide.remove(), throwsA(GuideFailure.storage));
        busy.rollback();
        expect(guide.saved, imported);
        expect(
          (await restored.vault.read(VaultKey.guide)).url == address.url,
          isTrue,
        );
        await guide.remove();
        await guide.remove();
        expect(guide.saved, isNull);
        await expectLater(
          restored.vault.read(VaultKey.guide),
          throwsA(VaultFailure.missing),
        );
        final access = ManageProtection(
          SecureProtection(db, restored.vault),
          stop: () {},
        );
        final search = restored.openSearch();
        addTearDown(search.retire);
        expect(restored.openSearch, throwsA(DatabaseFailure.busy));
        Future<Iterable<SearchHit>> movies() async =>
            (await search.read(SearchQuery('test item')).single).hits.where(
              (hit) => hit.kind == SearchKind.movie,
            );
        expect(access.access(group), Access.locked);
        expect(await movies(), isEmpty);
        final page = LibraryPage(LibraryKind.movies);
        expect(db.listings(page), isEmpty);
        const challenge = (action: Action.unlock, group: group);
        expect(
          await access.submit(challenge, current: '9999'),
          Decision.incorrect,
        );
        expect(db.listings(page), isEmpty);
        expect(
          await access.submit(challenge, current: '0359'),
          Decision.accepted,
        );
        expect(db.listings(page), hasLength(1));
        final movie = (await movies()).single;
        expect(search.allows(movie), isTrue);
        access.close();
        expect(search.allows(movie), isFalse);
        expect(await movies(), isEmpty);

        // The signed-in library executes this sequence after confirmation.
        final retired = search.retire();
        db.markResetPending();
        await retired;
        db.reset(keepPending: true);
        await restored.vault.clear();
        db.reset();
        expect(db.hasProtection, isFalse);
        expect(db.isSaved(favourite), isFalse);
        expect(db.count(LibraryKind.live), isNull);
        for (final key in [VaultKey.login, VaultKey.guide, VaultKey.verifier]) {
          await expectLater(
            restored.vault.read(key),
            throwsA(VaultFailure.missing),
          );
        }
        restored.close();
        upgrade.host.close();
        expect(await launch(folder).host.signIn.restore(), isA<NeedsSetup>());
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
}
