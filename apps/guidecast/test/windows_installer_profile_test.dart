import 'dart:convert';
import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_domain/guide_domain.dart' show ScheduleFeed;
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
    bool unexpected = false;
    Future<void> run(String stage) => _fixture(
      stage,
      folder,
      account,
      library,
      listener.port,
      store.open,
      (vault, {required seeded}) async {
        if (unexpected) throw VaultFailure.invalid;
        if (!seeded) await _empty(vault);
      },
    );

    setUp(() async {
      folder = Directory.systemTemp.createTempSync('setup-test-');
      addTearDown(() => folder.deleteSync(recursive: true));
      listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(listener.close);
      account = VaultAccount.generate();
      library = VaultAccount.generate();
      store = FakeVaultStore();
      unexpected = false;
      file('account.id').writeAsStringSync(account.id);
      file('installer-test.txt').writeAsStringSync(library.id);
    });

    test(
      'rehearse installer fixture with isolated SQLite and a fake vault',
      () async {
        await run('seed');
        await run('correct');
        await run('reopen');
        await run('verify');
        await run('cleanup');
        expect(folder.listSync().length, 2);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'refuse an unchanged guide on reopen without resetting the library',
      () async {
        await run('seed');
        await expectLater(run('reopen'), throwsA(isA<TestFailure>()));
        expect(file('${library.id}.sqlite').existsSync(), isTrue);
        await run('verify');
        await run('cleanup');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'reject synthetic login traces before opening or deleting sidecars',
      () async {
        await run('seed');
        // A new rollback journal belongs only to this isolated test.
        final journal = file('${library.id}.sqlite-journal')
          ..createSync(exclusive: true);
        for (final marker in [_user, _password, _origin(listener.port)]) {
          for (final value in [marker, marker.split('').join('\x00')]) {
            final bytes = [255, 0, ...value.codeUnits, 0, 254];
            journal.writeAsBytesSync(bytes);
            await expectLater(
              run('correct'),
              throwsA(
                isA<TestFailure>().having(
                  (failure) => failure.message,
                  'reason',
                  _unsafeStorage,
                ),
              ),
            );
            expect(journal.readAsBytesSync(), bytes);
          }
        }
        journal.deleteSync();
        await run('verify');
        await run('cleanup');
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
      'refuse unexpected records at every stage without erasing data',
      () async {
        final vault = store.open(account);
        addTearDown(vault.close);
        unexpected = true;
        await expectLater(run('seed'), throwsA(VaultFailure.invalid));
        expect(folder.listSync(), hasLength(2));
        await _empty(vault);
        unexpected = false;
        await run('seed');
        unexpected = true;
        for (final stage in ['correct', 'reopen', 'verify', 'cleanup']) {
          await expectLater(run(stage), throwsA(VaultFailure.invalid));
        }
        unexpected = false;
        await run('verify');
        await run('cleanup');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('a replaced login or PIN blocks verification and cleanup', () async {
      await run('seed');
      final vault = store.open(account);
      addTearDown(vault.close);
      final login = await vault.read(VaultKey.login);
      final verifier = await vault.read(VaultKey.verifier);
      Future<void> refuse() async {
        for (final stage in ['correct', 'reopen', 'verify', 'cleanup']) {
          await expectLater(run(stage), throwsA(isA<TestFailure>()));
          expect(file('installer-vault.txt').existsSync(), isTrue);
          expect(file('${library.id}.sqlite').existsSync(), isTrue);
        }
      }

      final changed = ProviderCredentials(
        login.server,
        login.username,
        'other',
        library: library,
      );
      await vault.replace(changed);
      await refuse();
      expect(await vault.read(VaultKey.login), same(changed));
      await vault.replace(login);
      final db = MemoryDatabase();
      addTearDown(db.close);
      await SecureProtection(db, vault).replace('2468', current: () => true);
      final other = await vault.read(VaultKey.verifier);
      await refuse();
      expect(await vault.read(VaultKey.verifier), same(other));
      await vault.replace(verifier);
      await run('verify');
      // Cleanup follows a successful reset and cannot clear a new PIN.
      await vault.replace(other);
      await expectLater(run('cleanup'), throwsA(isA<TestFailure>()));
      expect(await vault.read(VaultKey.verifier), same(other));
      await vault.delete(VaultKey.verifier);
      await run('cleanup');
    }, timeout: const Timeout(Duration(minutes: 2)));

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
      checkWindowsInstallerVault,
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

const _user = 'installer-fixture-user-42';
const _password = 'installer-fixture-password-73';
const _unsafeStorage = 'Unexpected login data in local storage.';

// Scan only this fixture's allowlisted database files, before opening SQLite
// could recover a journal or checkpoint a WAL. Never log bytes or matches.
void _checkStorage(List<File> files, int port) {
  for (final file in files) {
    if (!file.existsSync()) continue;
    if (file.lengthSync() > 16 * 1024 * 1024) {
      fail('Unexpected installer database size.');
    }
    final contents = latin1.decode(file.readAsBytesSync());
    for (final marker in [_user, _password, _origin(port)]) {
      // The ASCII canaries are contiguous in UTF-8 and interleaved with
      // zero bytes in both UTF-16 byte orders.
      if (contents.contains(marker) ||
          contents.contains(marker.split('').join('\x00'))) {
        fail(_unsafeStorage);
      }
    }
  }
}

Future<void> _fixture(
  String step,
  Directory folder,
  VaultAccount account,
  VaultAccount library,
  int port,
  CredentialVault Function(VaultAccount) open,
  Future<void> Function(CredentialVault, {required bool seeded}) checkVault,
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
  if (!['seed', 'correct', 'reopen', 'verify', 'cleanup'].contains(step) ||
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

  // A normal vault read may finish an interrupted delete. Inspect the
  // physical records before typed reads, even on an apparently empty profile.
  Future<PinVerifier> inspectOwner(CredentialVault vault) async {
    await checkVault(vault, seeded: true);
    final saved = await vault.read(VaultKey.login);
    if (saved.library?.id != library.id ||
        saved.server != _origin(port) ||
        saved.username != _user ||
        saved.password != _password) {
      fail('Unexpected saved account.');
    }
    await expectLater(
      vault.read(VaultKey.guide),
      throwsA(VaultFailure.missing),
    );
    return vault.read(VaultKey.verifier);
  }

  late PinVerifier original;
  final vault = open(account);
  try {
    if (step == 'seed') {
      await checkVault(vault, seeded: false);
      claim.createSync(exclusive: true);
      claim.writeAsStringSync(owner, flush: true);
      await vault.replace(
        ProviderCredentials(_origin(port), _user, _password, library: library),
      );
    } else if (step != 'cleanup') {
      original = await inspectOwner(vault);
      _checkStorage(files, port);
      // Validate the fixture's PIN without opening or changing its database.
      final scratch = MemoryDatabase();
      try {
        if (!await SecureProtection(scratch, vault).matches('0359')) {
          fail('Unexpected installer PIN.');
        }
      } finally {
        scratch.close();
      }
    } else {
      // Only verification may reset the vault. Refuse all residual records,
      // including any new login or PIN that appeared after the reset.
      await checkVault(vault, seeded: false);
      _checkStorage(files, port);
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
      final guide = ProviderGuide(db, session.network, session.vault);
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
            GuideStation(_manual.id),
            GuideInterval(
              _manual.id,
              now,
              now.add(const Duration(minutes: 10)),
              'Regional bulletin',
            ),
          ])
          ..commit(now);
        // The corrected window and the raw one do not overlap.
        guide.save('8', _manual, 30, 0, -5);
        db.save(favourite, enabled: true);
        db.changeGroup(hidden, GroupChange.hide);
        expect(await policy.replace('0359', current: () => true), isTrue);
        policy.protect(group, enabled: true);
        policy.protect(_liveGroup, enabled: true);
        return;
      }

      for (final kind in LibraryKind.values) {
        expect(db.count(kind), 1);
      }
      expect(db.isSaved(favourite), isTrue);
      expect(db.groupIndex(hidden, includeHidden: true), 0);
      expect(db.groupIndex(hidden, includeHidden: false), isNull);
      final access = ManageProtection(policy, stop: () {});
      try {
        final page = LibraryPage(LibraryKind.movies);
        expect(access.access(group), Access.locked);
        expect(db.listings(page), isEmpty);
        const challenge = (action: Action.unlock, group: group);
        if (step == 'verify') {
          expect(
            await access.submit(challenge, current: '9999'),
            Decision.incorrect,
          );
          expect(db.listings(page), isEmpty);
        }
        expect(
          await access.submit(challenge, current: '0359'),
          Decision.accepted,
        );
        expect(db.listings(page), hasLength(1));
        // The movie and live groups share an ID, but never an unlock.
        await _verifyOfflineGuide(db, guide, access, step);
      } finally {
        access.close();
      }

      final current = await inspectOwner(session.vault);
      if (current.salt != original.salt ||
          current.digest != original.digest ||
          current.iterations != original.iterations) {
        fail('Installer PIN changed during verification.');
      }
      if (step != 'verify') return;
      // Exercise confirmed reset through the same storage boundaries.
      db.markResetPending();
      db.reset(keepPending: true);
      await session.vault.clear();
      db.reset();
      expect(db.hasProtection, isFalse);
      expect(db.isSaved(favourite), isFalse);
      expect(db.count(LibraryKind.live), isNull);
      await checkVault(session.vault, seeded: false);
    } finally {
      session.close();
    }
    expect(await app.host.signIn.restore(), isA<NeedsSetup>());
  } finally {
    app.host.close();
  }
}

const _liveGroup = (family: Family.live, id: '7');
const _manual = (feed: ScheduleFeed.provider, id: 'regional');

Future<void> _verifyOfflineGuide(
  LocalDatabase db,
  ProviderGuide guide,
  ManageProtection access,
  String step,
) async {
  final raw = guide.lastSuccess!;
  final corrected = raw.add(const Duration(minutes: 25));
  final end = corrected.add(const Duration(minutes: 10));
  final saved = LibraryPage(LibraryKind.live, group: LibraryPage.favourites);
  Future<List<LibraryMatch>> matches(String query) async =>
      (await db.search.read(query, offset: 0, limit: 5)).programmes;
  bool selectable(LibraryMatch hit) =>
      db.search.contains(hit.id, hit.title, hit.start!, hit.slot!);

  Future<void> expectConcealed() async {
    expect(access.access(_liveGroup), Access.locked);
    expect(db.listings(saved), isEmpty);
    expect(db.hasStation(GuideSource.provider, '8'), isFalse);
    expect(db.hasStation(GuideSource.provider, _manual.id), isFalse);
    expect(
      guide.read('8', raw.subtract(const Duration(hours: 1)), end),
      isEmpty,
    );
    expect(await matches('bulletin'), isEmpty);
    expect(await matches('show'), isEmpty);
  }

  await expectConcealed();
  const unlock = (action: Action.unlock, group: _liveGroup);
  expect(await access.submit(unlock, current: '0359'), Decision.accepted);
  expect(db.listings(saved).single.id, '8');
  expect(db.hasStation(GuideSource.provider, '8'), isTrue);
  expect(db.hasStation(GuideSource.provider, _manual.id), isTrue);
  Future<LibraryMatch> checkProjection({
    required bool earlier,
    bool manual = true,
  }) async {
    final settings = guide.settings('8');
    expect(settings.automatic, (feed: ScheduleFeed.provider, id: '8'));
    expect(settings.manual, manual ? _manual : null);
    expect((
      settings.provider,
      settings.channel,
    ), earlier ? (-30, 5) : (30, -5));
    final start = earlier
        ? raw.subtract(const Duration(minutes: 25))
        : corrected;
    final length = Duration(minutes: manual ? 10 : 60);
    final stop = start.add(length);
    if (manual) expect(guide.read('8', raw, corrected), isEmpty);
    final show = guide.read('8', start, stop).single;
    expect(show.title, manual ? 'Regional bulletin' : 'Show');
    expect((show.start, show.stop), (start, stop));
    expect(await matches(manual ? 'show' : 'bulletin'), isEmpty);
    final hit = (await matches(manual ? 'bulletin' : 'show')).single;
    expect((hit.id, hit.title, hit.start), ('8', show.title, start));
    expect(hit.slot!.station, manual ? _manual.id : '8');
    expect((hit.slot!.from, hit.slot!.until), (raw, raw.add(length)));
    expect(selectable(hit), isTrue);
    return hit;
  }

  // Check remapping and time correction independently. Both station IDs
  // must still belong to the protected channel when grants are revoked.
  var hit = await checkProjection(earlier: step == 'reopen');
  if (step == 'correct' || step == 'reopen') {
    if (step == 'correct') {
      guide.save('8', null, 30, 0, -5);
      expect(selectable(hit), isFalse);
      final automatic = await checkProjection(earlier: false, manual: false);
      guide.save('8', _manual, -30, 0, 5);
      expect(selectable(automatic), isFalse);
      // An interrupted replacement must leave the last good guide usable.
      db.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('8'),
          GuideInterval(
            '8',
            raw,
            raw.add(const Duration(hours: 1)),
            'Interrupted',
          ),
        ])
        ..rollback();
      expect(guide.lastSuccess, raw);
      expect(await matches('interrupted'), isEmpty);
    } else {
      guide.save('8', _manual, 30, 0, -5);
    }
    expect(selectable(hit), isFalse);
    hit = await checkProjection(earlier: step == 'correct');
  }

  access.relock();
  await expectConcealed();
  expect(selectable(hit), isFalse);
}
