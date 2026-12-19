import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guidecast/account.dart';
import 'package:guidecast/main.dart' show GuidecastRoot;
import 'package:guidecast/main_android.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:network_testing/network_testing.dart';
import 'package:protection_application/protection_application.dart';
import 'package:protection_data/protection_data.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

/// Same contracts on Linux with a simulated channel and on each Android ABI
/// with the real AndroidKeyStore. Only loopback and disposable data are used.
void androidContracts(
  Future<Directory> Function() applicationDirectory,
  CredentialVault Function(VaultAccount) openVault,
) {
  group('vault', () => vaultContract(openVault));

  group('network', () {
    networkContract(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var count = 0;
      server.listen((request) {
        count++;
        final path = request.uri.path;
        final response = request.response;
        response.statusCode = switch (path) {
          '/retry' when count == 1 => 503,
          '/redirect' => 302,
          _ => int.tryParse(path.substring(1)) ?? 200,
        };
        if (path == '/redirect') response.headers.set('location', '/ok');
        response.headers.set(
          'x-echo',
          request.headers.value('x-example') ?? '',
        );
        response.add([1, 2, 3]);
        response.close();
      });
      final origin = Uri.http('127.0.0.1:${server.port}', '/');
      return (
        client: createNetworkClient(
          OriginPolicy(consentedHttp: [origin]),
          limits: NetworkLimits(initialDelay: const Duration(milliseconds: 1)),
        ),
        origin: origin,
        count: () => count,
      );
    });
  });

  group('local library', () {
    late Directory home;
    setUp(() async {
      home = await (await applicationDirectory()).createTemp('contracts_');
      addTearDown(() => home.delete(recursive: true));
    });

    LocalDatabase open(String name) {
      final database = openLocalDatabase('${home.path}/$name.sqlite');
      addTearDown(database.close);
      return database;
    }

    databaseContract(() => open('library'));

    test(
      'offline TV reopen preserves consent, preferences and PIN restrictions',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        var calls = 0;
        server.listen((request) {
          calls++;
          request.response.write('{"user_info":{"status":"Active","auth":1}}');
          request.response.close();
        });
        final account = AccountHost(home, openVault: openVault);
        addTearDown(() async {
          account.close();
          final cleanup = openVault(account.account);
          try {
            await cleanup.clear();
          } finally {
            cleanup.close();
          }
        });
        expect(await account.signIn.restore(), isA<NeedsSetup>());
        final origin = 'http://127.0.0.1:${server.port}';
        final login = Login(origin, 'test-viewer', 'test-only');
        expect(await account.signIn(login), isA<NeedsConsent>());
        expect(calls, 0);
        expect(
          await account.signIn(login, approvedOrigin: origin),
          isA<SignedIn>(),
        );
        final scope = account.libraryId;
        final library = open(scope);
        const movies = LibraryKind.movies;
        const group = (family: Family.movies, id: 'private');
        const item = (family: Family.movies, id: '1');
        const unlock = (action: Action.unlock, group: group);
        const position = Duration(minutes: 7);
        final movie = ProgressKey.movie(item.id);
        final restricted = LibraryKey(movies, group.id);
        library.beginSection(movies)
          ..stage([
            GroupRow('public', 'Public'),
            GroupRow(group.id, 'Protected'),
            ListingRow(item.id, 'Shared movie', groups: ['public', group.id]),
            ListingRow('2', 'Public movie', groups: ['public']),
          ])
          ..commit();
        library.changeGroup(restricted, GroupChange.up);
        library.changeGroup(restricted, GroupChange.hide);
        library.save(movie.listing, enabled: true);
        final writer = library.progress.begin(movie);
        expect(
          writer.save(WatchProgress.resume(position, DateTime.utc(2026))),
          isTrue,
        );
        writer.close();
        final vault = openVault(account.account);
        addTearDown(vault.close);
        final policy = ManageProtection(
          SecureProtection(library, vault),
          stop: () {},
        );
        const pin = '0472';
        expect(
          await policy.submit(
            (action: Action.setPin, group: null),
            next: pin,
            confirmation: pin,
          ),
          Decision.accepted,
        );
        expect(
          await policy.submit((
            action: Action.protect,
            group: group,
          ), current: pin),
          Decision.accepted,
        );
        expect(
          await policy.submit(unlock, current: '1234'),
          Decision.incorrect,
        );
        policy.close();
        vault.close();
        library.close();
        account.close();
        await server.close(force: true);

        // Reopen through the shipped TV session factory. A new empty SQLite
        // file or a lost library handle must never count as a successful lock.
        final app = await androidTvApp(
          applicationDirectory: () async => home,
          openVault: openVault,
        );
        final fresh = app.home as GuidecastRoot;
        addTearDown(fresh.onClose);
        expect(await fresh.signIn.restore(), isA<SignedIn>());
        final session = fresh.openSession!();
        addTearDown(session.close);
        expect(
          (await session.vault.read(VaultKey.login)).library?.id == scope,
          isTrue,
        );
        expect(session.origins.allows(Uri.parse(origin)), isTrue);
        expect(
          session.origins.allows(Uri.parse('http://unapproved.invalid')),
          isFalse,
        );
        final db = session.database;
        final restored = ManageProtection(
          SecureProtection(db, session.vault),
          stop: () {},
        );
        addTearDown(restored.close);
        expect(await restored.configured(), isTrue);
        expect(db.pinAttempts.failures, 1);
        expect(db.count(movies), 2);
        expect(db.isSaved(movie.listing), isTrue);
        final groups = db.groups(LibraryPage(movies, includeHidden: true));
        expect(groups.map((g) => g.id), [group.id, 'public']);
        expect(groups.first.hidden, isTrue);
        final favourites = LibraryPage(movies, group: LibraryPage.favourites);
        void expectLocked() {
          expect(restored.access(group), Access.locked);
          expect(restored.mayOpen(item, const []), isFalse);
          expect(
            db.listings(LibraryPage(movies, group: 'public')).single.id,
            '2',
          );
          expect(db.listings(favourites), isEmpty);
          expect(db.progress.read(movie), isNull);
          expect(db.search.listing(movie.listing), isNull);
        }

        expectLocked();
        expect(
          await restored.submit(unlock, current: '1234'),
          Decision.incorrect,
        );
        expect(db.pinAttempts.failures, 2);
        expectLocked();
        expect(await restored.submit(unlock, current: pin), Decision.accepted);
        expect(db.pinAttempts.failures, 0);
        expect(restored.mayOpen(item, const []), isTrue);
        expect(db.listings(favourites).single.id, item.id);
        expect(db.progress.read(movie)?.position, position);
        expect(db.search.listing(movie.listing)?.title, 'Shared movie');
        restored.relock();
        expectLocked();
        await session.vault.delete(VaultKey.verifier);
        await expectLater(restored.configured(), throwsA(PinCause.missing));
        expect(
          await restored.submit(unlock, current: pin),
          Decision.unavailable,
        );
        expectLocked();
        expect(calls, 1);
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });
}
