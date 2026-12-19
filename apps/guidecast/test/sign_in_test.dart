import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:guidecast/account.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  for (final native in [false, if (Platform.isMacOS) true]) {
    test(
      'local Xtream, atomic preservation and offline reopening with native vault=$native',
      () async {
        final home = await Directory.systemTemp.createTemp('account_');
        addTearDown(() => home.delete(recursive: true));
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final origin = 'http://127.0.0.1:${server.port}';
        final foreign = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => foreign.close(force: true));
        var leaks = 0;
        foreign.listen((request) {
          leaks++;
          request.response.close();
        });
        var calls = 0;
        var mode = 'active';
        const secret = '  test + &?@ = ä  ';
        var validRequests = true;
        server.listen((request) async {
          calls++;
          final uri = request.uri;
          validRequests =
              validRequests &&
              uri.path == '/base/one/player_api.php' &&
              uri.queryParameters.length == 2 &&
              uri.queryParameters['username'] == 'sample-user' &&
              uri.queryParameters['password'] == secret;
          final response = request.response;
          if (mode == 'slow') return;
          if (mode == 'redirect') {
            response.statusCode = 302;
            response.headers.set(
              'Location',
              'http://127.0.0.1:${foreign.port}/private',
            );
          } else {
            response.write(switch (mode) {
              'active' =>
                '{"user_info":{"status":"Active","auth":1,"exp_date":null}}',
              'expired' => '{"user_info":{"status":"Expired","auth":"0"}}',
              'denied' => '{"user_info":{"auth":0}}',
              _ => 'raw synthetic invalid payload',
            });
          }
          await response.close();
        });
        final store = FakeVaultStore();
        final open = native ? createCredentialVault : store.open;
        AccountHost create() => AccountHost(
          home,
          openVault: open,
          connect: (policy) => createNetworkClient(
            policy,
            limits: NetworkLimits(
              maxRetries: 0,
              read: const Duration(seconds: 1),
            ),
          ),
        );
        final scope = create();
        addTearDown(scope.close);
        final account = scope.account;
        addTearDown(() async {
          final vault = open(account);
          try {
            await vault.clear();
          } finally {
            vault.close();
          }
        });
        expect(await scope.signIn.restore(), isA<NeedsSetup>());
        final candidate = Login('  $origin/base/one/  ', 'sample-user', secret);
        final challenge = await scope.signIn(candidate) as NeedsConsent;
        expect(challenge.origin, origin);
        expect(calls, 0);
        Future<SignInResult> validate() =>
            scope.signIn(candidate, approvedOrigin: challenge.origin);
        expect(await validate(), isA<SignedIn>());
        expect(calls, 1);
        final library = scope.libraryId;
        expect(library, isNot(account.id));
        expect(scope.activePolicy.allows(Uri.parse(origin)), isTrue);
        expect(
          scope.activePolicy.allows(
            Uri.parse('http://127.0.0.1:${foreign.port}'),
          ),
          isFalse,
        );
        for (final entry in {
          'denied': SignInFailure.rejected,
          'expired': SignInFailure.expired,
          'malformed': SignInFailure.malformed,
          'redirect': SignInFailure.redirect,
          'slow': SignInFailure.unreachable,
        }.entries) {
          mode = entry.key;
          final result = await validate() as SignInFailed;
          expect(result.reason, entry.value);
          expect(
            '$result',
            isNot(matches('sample-user|127.0.0.1|raw synthetic|test ')),
          );
        }
        expect(validRequests, isTrue);
        expect(leaks, 0);
        expect(calls, 6);
        scope.close();
        final reopened = create();
        addTearDown(reopened.close);
        expect(await reopened.signIn.restore(), isA<SignedIn>());
        expect(calls, 6);
        expect(reopened.account.id, account.id);
        expect(reopened.activePolicy.allows(Uri.parse(origin)), isTrue);
        final reader = open(reopened.account);
        addTearDown(reader.close);
        final saved = await reader.read(VaultKey.login);
        expect(reopened.libraryId, library);
        expect(saved.library!.id, library);
        expect(saved.server, '$origin/base/one');
        expect(saved.password == secret, isTrue);
        expect(saved.username == 'sample-user', isTrue);
        final metadata = home
            .listSync(recursive: true)
            .whereType<File>()
            .toList();
        final files = {
          for (final file in metadata) file.uri.pathSegments.last: file,
        };
        expect(
          files.keys,
          unorderedEquals([
            'account.id',
            '${account.id}.signout.lock',
            '${account.id}.signout.completed',
          ]),
        );
        expect(files['account.id']!.readAsStringSync(), account.id);
        expect(files['${account.id}.signout.lock']!.lengthSync(), 0);
        expect(
          files['${account.id}.signout.completed']!.readAsStringSync(),
          matches(RegExp(r'^[a-f0-9]{32}$')),
        );
      },
    );
  }

  test(
    'corrupt metadata cannot silently replace the stored identity',
    () async {
      final home = await Directory.systemTemp.createTemp('account_');
      addTearDown(() => home.delete(recursive: true));
      final file = File('${home.path}/account.id')..writeAsStringSync('broken');
      expect(() => AccountHost(home), throwsA(VaultFailure.invalid));
      expect(file.readAsStringSync(), 'broken');
    },
  );
}
