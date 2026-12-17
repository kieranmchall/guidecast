import 'dart:async';
import 'dart:convert';

import 'package:account_data/account_data.dart';
import 'package:account_domain/account_domain.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final login = const Login(
  'tv.example:8443/path/',
  'synthetic',
  ' secret&+ ',
).validate();
NetworkResponse _response(String json, {String? redirect}) => NetworkResponse(
  redirect == null ? 200 : 302,
  NetworkHeaders({
    if (redirect != null) 'location': [redirect],
  }),
  Stream.value(utf8.encode(json)),
);
const active = '{"user_info":{"auth":"1","status":"Active","exp_date":"2000"}}';

void main() {
  late FakeVaultStore store;
  late CredentialVault vault;
  late XtreamAccounts accounts;
  late FutureOr<NetworkResponse> Function(NetworkRequest) respond;
  late int requests;
  setUp(() {
    store = FakeVaultStore();
    vault = store.open(VaultAccount.generate());
    requests = 0;
    respond = (_) => _response(active);
    accounts = XtreamAccounts(
      vault,
      (policy) => ScopedNetworkClient(
        FakeNetworkTransport((request, _) {
          requests++;
          return respond(request);
        }),
        policy,
        NetworkLimits(maxRetries: 0),
      ),
      now: () => DateTime.fromMillisecondsSinceEpoch(1000000),
    );
    addTearDown(vault.close);
    addTearDown(accounts.cancel);
  });

  test(
    'finish interrupted vault reset before offering fresh sign in',
    () async {
      await accounts.authenticate(login);
      store.failure = VaultFailure.denied;
      await expectLater(vault.clear(), throwsA(VaultFailure.cleanupRequired));
      await expectLater(accounts.restore(), throwsA(SignInFailure.storage));
      store.failure = null;
      expect(await accounts.restore(), isFalse);
      await expectLater(
        vault.read(VaultKey.login),
        throwsA(VaultFailure.missing),
      );
    },
  );

  test('response and credential material stay out of diagnostics', () async {
    NetworkRequest? seen;
    respond = (r) {
      seen = r;
      return _response(active);
    };
    await accounts.authenticate(login);
    expect(seen!.uri.path, '/path/player_api.php');
    expect(seen!.uri.queryParameters, {
      'username': login.username,
      'password': login.password,
    });
    final saved = await vault.read(VaultKey.login);
    expect(saved.password, login.password);
    expect(
      '$seen $saved $login',
      isNot(matches('synthetic|secret|tv.example|user_info')),
    );
  });

  test(
    'reject before dispatch and refuse redirect with no second request',
    () async {
      final insecure = const Login('http://tv.example', 'u', 'p').validate();
      await expectLater(
        accounts.authenticate(insecure),
        throwsA(SignInFailure.redirect),
      );
      expect(requests, 0);
      for (final destination in [
        'http://tv.example:8443/private',
        'https://other.example/',
      ]) {
        respond = (_) => _response('', redirect: destination);
        await expectLater(
          accounts.authenticate(login),
          throwsA(SignInFailure.redirect),
        );
      }
      expect(requests, 2);
    },
  );

  test('account and subscription checks, malformed and oversized bodies preserve prior login', () async {
    await vault.replace(
      ProviderCredentials('https://old.example', 'old', 'safe'),
    );
    for (final entry in {
      '{"user_info":{"auth":0}}': SignInFailure.rejected,
      '{"user_info":{"auth":1,"status":"Disabled"}}': SignInFailure.rejected,
      '{"user_info":{"auth":1,"status":"Expired"}}': SignInFailure.expired,
      '{"user_info":{"auth":1,"status":"Active","exp_date":"1000"}}':
          SignInFailure.expired,
      '{"user_info":{"auth":1,"status":"Active","exp_date":"bad"}}':
          SignInFailure.malformed,
      '{"user_info":{"auth":1}}': SignInFailure.malformed,
      '{"user_info":[]}': SignInFailure.malformed,
      'private raw data': SignInFailure.malformed,
      ' ' * (1024 * 1024 + 1): SignInFailure.malformed,
    }.entries) {
      respond = (_) => _response(entry.key);
      await expectLater(accounts.authenticate(login), throwsA(entry.value));
      expect((await vault.read(VaultKey.login)).username, 'old');
    }
    store.failure = VaultFailure.denied;
    respond = (_) => _response(active);
    await expectLater(
      accounts.authenticate(login),
      throwsA(SignInFailure.storage),
    );
    await expectLater(accounts.restore(), throwsA(SignInFailure.storage));
    store.failure = null;
    expect((await vault.read(VaultKey.login)).username, 'old');
  });

  test('TLS errors do not grant access or replace a login', () async {
    respond = (_) => throw NetworkFailure.tls;
    await expectLater(
      accounts.authenticate(login),
      throwsA(SignInFailure.certificate),
    );
    expect(await accounts.restore(), isFalse);
  });

  test(
    'late network completion after cancellation cannot save a login',
    () async {
      final delayed = Completer<NetworkResponse>();
      respond = (_) => delayed.future;
      final check = expectLater(
        accounts.authenticate(login),
        throwsA(SignInFailure.cancelled),
      );
      await Future<void>.delayed(Duration.zero);
      accounts.cancel();
      delayed.complete(_response(active));
      await check;
      expect(await accounts.restore(), isFalse);
    },
  );
}
