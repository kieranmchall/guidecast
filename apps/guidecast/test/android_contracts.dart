import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guidecast/account.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:network_testing/network_testing.dart';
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
      'consented login and library survive offline host replacement',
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
        final key = LibraryKey(LibraryKind.movies, '1');
        library.beginSection(LibraryKind.movies)
          ..stage([ListingRow('1', 'Synthetic')])
          ..commit();
        library.save(key, enabled: true);
        library.close();
        account.close();
        await server.close(force: true);
        final fresh = AccountHost(home, openVault: openVault);
        addTearDown(fresh.close);
        expect(await fresh.signIn.restore(), isA<SignedIn>());
        expect(fresh.libraryId == scope, isTrue);
        expect(open(fresh.libraryId).isSaved(key), isTrue);
        expect(calls, 1);
      },
    );
  });
}
