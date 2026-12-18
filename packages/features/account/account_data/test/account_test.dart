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
    'only reported whole counts can establish idle or active status',
    () async {
      for (final (value, busy) in <(Object?, bool?)>[
        (0, false),
        (0.0, null),
        ('0', false),
        ('0.00', false),
        (1, true),
        (1.0, true),
        ('1.0', true),
        (null, null),
        ('0x0', null),
        ('1e-500', null),
        ('0.5', null),
        (-1, null),
        ('NaN', null),
        (false, null),
      ]) {
        respond = (_) => _response(
          jsonEncode({
            'user_info': {'auth': 1, 'status': 'Active', 'active_cons': value},
          }),
        );
        await accounts.authenticate(login);
        expect(accounts.reportedConnections, isTrue);
        expect(accounts.connectionInUse, busy);
      }
      respond = (_) => _response(
        '{"user_info":{"auth":1,"status":"Active","active_cons":1e-500}}',
      );
      await accounts.authenticate(login);
      expect(accounts.reportedConnections, isTrue);
      expect(accounts.connectionInUse, isNull);
      respond = (_) => _response(active);
      await accounts.authenticate(login);
      expect(accounts.reportedConnections, isFalse);
    },
  );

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

  Future<void> denyRestore([VaultFailure failure = VaultFailure.denied]) async {
    store.failure = failure;
    await expectLater(accounts.restore(), throwsA(SignInFailure.accessDenied));
  }

  test(
    'denial is not setup and cannot change identity or dispatch while locked',
    () async {
      final saved = ProviderCredentials(
        login.server.toString(),
        login.username,
        'original',
        library: VaultAccount.generate(),
      );
      await vault.replace(saved);
      await denyRestore();
      await expectLater(
        accounts.authenticate(login),
        throwsA(SignInFailure.accessDenied),
      );
      store.failure = null;
      for (final candidate in [
        const Login('other.example', 'synthetic', 'sample'),
        const Login('tv.example:8443/path', 'other', 'sample'),
        const Login('tv.example:8443/other', 'synthetic', 'sample'),
      ]) {
        await expectLater(
          accounts.authenticate(candidate.validate()),
          throwsA(SignInFailure.differentAccount),
        );
      }
      expect(requests, 0);
      expect(await vault.read(VaultKey.login), same(saved));
      await vault.delete(VaultKey.login);
      await expectLater(
        accounts.authenticate(login),
        throwsA(SignInFailure.storage),
      );
      await expectLater(accounts.restore(), throwsA(SignInFailure.storage));
      expect(requests, 0);
    },
  );

  test(
    'recovery validates the same identity and preserves library, guide and PIN',
    () async {
      final library = VaultAccount.generate();
      final saved = ProviderCredentials(
        'https://TV.example:8443/path/',
        login.username,
        'original',
        library: library,
      );
      final guide = GuideAddress('https://guide.invalid/');
      final verifier = PinVerifier(
        base64Encode(List.filled(16, 1)),
        base64Encode(List.filled(32, 2)),
        1,
      );
      await vault.replace(saved);
      await vault.replace(guide);
      await vault.replace(verifier);
      await denyRestore(VaultFailure.inaccessible);
      store.failure = null;
      respond = (_) => _response('{"user_info":{"auth":0}}');
      await expectLater(
        accounts.authenticate(login),
        throwsA(SignInFailure.rejected),
      );
      expect(await vault.read(VaultKey.login), same(saved));
      expect(() => accounts.activePolicy, throwsA(SignInFailure.storage));
      respond = (_) => _response(active);
      await accounts.authenticate(login);
      expect(requests, 2);
      expect(accounts.library?.id, library.id);
      final recovered = await vault.read(VaultKey.login);
      expect(recovered.library?.id, library.id);
      expect(recovered.password == login.password, isTrue);
      expect(await vault.read(VaultKey.guide), same(guide));
      expect(await vault.read(VaultKey.verifier), same(verifier));
      expect(await accounts.restore(), isTrue);
      expect(accounts.library?.id, library.id);
      expect(requests, 2);
    },
  );

  test(
    'a second denial or a changed library during verification blocks recovery',
    () async {
      final original = ProviderCredentials(
        login.server.toString(),
        login.username,
        'original',
      );
      await vault.replace(original);
      await denyRestore();
      store.failure = null;
      respond = (_) {
        store.failure = VaultFailure.denied;
        return _response(active);
      };
      await expectLater(
        accounts.authenticate(login),
        throwsA(SignInFailure.accessDenied),
      );
      store.failure = null;
      expect(await vault.read(VaultKey.login), same(original));
      final other = ProviderCredentials(
        login.server.toString(),
        login.username,
        'original',
        library: VaultAccount.generate(),
      );
      respond = (_) async {
        await vault.replace(other);
        return _response(active);
      };
      await expectLater(
        accounts.authenticate(login),
        throwsA(SignInFailure.storage),
      );
      expect(await vault.read(VaultKey.login), same(other));
      expect(() => accounts.activePolicy, throwsA(SignInFailure.storage));
    },
  );

  test(
    'legacy library stays unscoped and unchanged login needs no write',
    () async {
      final saved = ProviderCredentials(
        login.server.toString(),
        login.username,
        login.password,
      );
      await vault.replace(saved);
      await denyRestore();
      store.failure = null;
      store.afterMutation = () async => throw StateError('unexpected mutation');
      await accounts.authenticate(login);
      expect(await vault.read(VaultKey.login), same(saved));
      expect(accounts.library, isNull);
      expect(requests, 1);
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
    await expectLater(accounts.restore(), throwsA(SignInFailure.accessDenied));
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
