import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:database_core/database_core.dart';
import 'package:guidecast/main_windows.dart' hide main;
import 'package:protection_application/protection_application.dart';
import 'package:protection_data/protection_data.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/windows_vault.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  final env = Platform.environment;
  final step = env['GUIDECAST_INSTALLER_STEP'];
  if (step == null) {
    late Directory folder;
    late ServerSocket listener;
    late VaultAccount account, library;
    late FakeVaultStore store;
    File file(String name) => File('${folder.path}/$name');
    Future<void> run(String stage) =>
        _fixture(stage, folder, account, library, listener.port, store.open);

    setUp(() async {
      folder = Directory.systemTemp.createTempSync('setup-test-');
      addTearDown(() => folder.deleteSync(recursive: true));
      listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(listener.close);
      account = VaultAccount.generate();
      library = VaultAccount.generate();
      store = FakeVaultStore();
      file('account.id').writeAsStringSync(account.id);
      file('installer-test.txt').writeAsStringSync(library.id);
    });

    test(
      'rehearse installer fixture with isolated SQLite and a fake vault',
      () async {
        await run('seed');
        await run('verify');
        await run('cleanup');
        expect(folder.listSync().length, 2);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('refuse a wrong marker, existing library or occupied vault', () async {
      final marker = file('installer-test.txt');
      final db = file('${library.id}.sqlite');
      final vault = store.open(account);
      addTearDown(vault.close);
      marker.writeAsStringSync(VaultAccount.generate().id);
      await expectLater(run('seed'), throwsA(isA<TestFailure>()));
      marker.writeAsStringSync(library.id);
      db.writeAsStringSync('existing');
      await expectLater(run('seed'), throwsA(isA<TestFailure>()));
      expect(db.readAsStringSync(), 'existing');
      await _empty(vault);
      db.deleteSync();
      final prior = GuideAddress(_origin(listener.port));
      await vault.replace(prior);
      await expectLater(run('seed'), throwsA(isA<TestFailure>()));
      expect(await vault.read(VaultKey.guide), same(prior));
      expect(folder.listSync().length, 2);
    });

    test(
      'refuse cleanup after a handle change and preserve both accounts',
      () async {
        await run('seed');
        final other = VaultAccount.generate();
        final second = store.open(other);
        addTearDown(second.close);
        final prior = GuideAddress(_origin(listener.port));
        await second.replace(prior);
        file('account.id').writeAsStringSync(other.id);
        await expectLater(run('cleanup'), throwsA(isA<TestFailure>()));
        expect(await second.read(VaultKey.guide), same(prior));
        file('account.id').writeAsStringSync(account.id);
        await run('verify');
        await run('cleanup');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
    return;
  }

  // Only windows/test/installer.ps1 may use the native profile. Do not
  // accept a path or a server from a command-line argument.
  test('disposable-installer-profile', () async {
    if (!Platform.isWindows ||
        env['GITHUB_ACTIONS'] != 'true' ||
        env['GUIDECAST_INSTALLER_RUNNER'] != 'github-hosted' ||
        env['GITHUB_JOB'] != 'windows-setup' ||
        env['GITHUB_EVENT_NAME'] != 'pull_request' ||
        env['GITHUB_REPOSITORY'] != 'kieranmchall/guidecast' ||
        env['GITHUB_ACTOR'] != 'kieranmchall' ||
        env['GITHUB_TRIGGERING_ACTOR'] != 'kieranmchall' ||
        env['RUNNER_OS'] != 'Windows' ||
        env['RUNNER_ARCH'] != 'X64' ||
        !FileSystemEntity.identicalSync(
          Directory.current.path,
          '${env['GITHUB_WORKSPACE']}/apps/guidecast',
        )) {
      fail('Disposable Windows installer job required.');
    }
    final local = Directory(env['LOCALAPPDATA']!);
    if (!local.isAbsolute) fail('Expected a local profile.');
    await _fixture(
      step,
      Directory('${local.path}/Guidecast'),
      VaultAccount.restore(env['GUIDECAST_INSTALLER_ACCOUNT']!),
      VaultAccount.restore(env['GUIDECAST_INSTALLER_MARKER']!),
      int.parse(env['GUIDECAST_INSTALLER_PORT']!),
      createWindowsCredentialVault,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}

String _origin(int port) => Uri(
  scheme: 'http',
  host: InternetAddress.loopbackIPv4.address,
  port: port,
).toString();

Future<void> _empty(CredentialVault vault) async {
  for (final key in [VaultKey.login, VaultKey.guide, VaultKey.verifier]) {
    await expectLater(vault.read(key), throwsA(VaultFailure.missing));
  }
}

Future<void> _fixture(
  String step,
  Directory folder,
  VaultAccount account,
  VaultAccount library,
  int port,
  CredentialVault Function(VaultAccount) open,
) async {
  File file(String name) => File('${folder.path}/$name');
  final claim = file('installer-vault.txt');
  final database = '${library.id}.sqlite';
  final files = [
    for (final suffix in ['', '-journal', '-wal', '-shm'])
      file('$database$suffix'),
  ];
  final allowed = {
    'installer-test.txt',
    'account.id',
    'instance.lock',
    if (step != 'seed') ...[
      'installer-vault.txt',
      for (final f in files) f.uri.pathSegments.last,
    ],
  };
  if (!['seed', 'verify', 'cleanup'].contains(step) ||
      port < 1 ||
      port > 65535 ||
      account.id == library.id ||
      FileSystemEntity.typeSync(folder.path, followLinks: false) !=
          FileSystemEntityType.directory ||
      folder
          .listSync(followLinks: false)
          .any(
            (item) =>
                item is! File || !allowed.contains(item.uri.pathSegments.last),
          ) ||
      file('installer-test.txt').readAsStringSync() != library.id ||
      file('account.id').readAsStringSync() != account.id) {
    fail('Refusing an unexpected installer profile.');
  }

  final owner = '${library.id}:${account.id}';
  if (step != 'seed' && claim.readAsStringSync() != owner) {
    fail('Missing installer ownership record.');
  }

  final vault = open(account);
  try {
    if (step == 'seed') {
      await _empty(vault);
      claim.createSync(exclusive: true);
      claim.writeAsStringSync(owner, flush: true);
      await vault.replace(
        ProviderCredentials(
          _origin(port),
          'fixture',
          'synthetic',
          library: library,
        ),
      );
    } else {
      // Never reset or clean up a login from a different test run.
      try {
        final saved = await vault.read(VaultKey.login);
        if (saved.library?.id != library.id || saved.server != _origin(port)) {
          fail('Unexpected saved account.');
        }
      } on VaultFailure catch (failure) {
        if (step != 'cleanup' || failure != VaultFailure.missing) rethrow;
      }
      await expectLater(
        vault.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
    }
    if (step == 'cleanup') {
      await vault.clear();
      await _empty(vault);
      for (final file in files) {
        if (file.existsSync()) file.deleteSync();
      }
      claim.deleteSync();
      return;
    }
  } finally {
    vault.close();
  }

  final app = WindowsInstallation(
    folder,
    openVault: (actual) {
      if (actual.id != account.id) fail('Unexpected account.');
      return open(actual);
    },
  );
  try {
    expect(await app.host.signIn.restore(), isA<SignedIn>());
    expect(app.host.libraryId == library.id, isTrue);
    final session = app.openSession();
    try {
      final db = session.database;
      final favourite = LibraryKey(LibraryKind.live, '8');
      final hidden = LibraryKey(LibraryKind.series, '7');
      const group = (family: Family.movies, id: '7');
      final policy = SecureProtection(db, session.vault);
      if (step == 'seed') {
        // Keep every section fresh to suppress automatic refresh. No
        // artwork, media or external references are present.
        final now = DateTime.now().toUtc();
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([
              GroupRow('7', 'Group'),
              ListingRow(
                '8',
                'Item',
                groups: ['7'],
                guideId: kind == LibraryKind.live ? '8' : null,
              ),
            ])
            ..commit(success: now);
        }
        db.beginGuide(GuideSource.provider)
          ..stage([
            GuideStation('8'),
            GuideInterval('8', now, now.add(const Duration(hours: 1)), 'Show'),
          ])
          ..commit(now);
        db.save(favourite, enabled: true);
        db.changeGroup(hidden, GroupChange.hide);
        expect(await policy.replace('0359', current: () => true), isTrue);
        policy.protect(group, enabled: true);
        return;
      }

      for (final kind in LibraryKind.values) {
        expect(db.count(kind), 1);
      }
      expect(db.hasStation(GuideSource.provider, '8'), isTrue);
      expect(db.isSaved(favourite), isTrue);
      expect(db.groupIndex(hidden, includeHidden: true), 0);
      expect(db.groupIndex(hidden, includeHidden: false), isNull);
      final access = ManageProtection(policy, stop: () {});
      try {
        final page = LibraryPage(LibraryKind.movies);
        expect(access.access(group), Access.locked);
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
      } finally {
        access.close();
      }

      // Exercise confirmed reset through the same storage boundaries.
      db.markResetPending();
      db.reset(keepPending: true);
      await session.vault.clear();
      db.reset();
      expect(db.hasProtection, isFalse);
      expect(db.isSaved(favourite), isFalse);
      expect(db.count(LibraryKind.live), isNull);
      await _empty(session.vault);
    } finally {
      session.close();
    }
    expect(await app.host.signIn.restore(), isA<NeedsSetup>());
  } finally {
    app.host.close();
  }
}
