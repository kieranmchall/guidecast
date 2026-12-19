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

class _BrokenVault implements CredentialVault {
  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) async {
    throw StateError('synthetic private detail');
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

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
    'unexpected storage error preserves the operation without raw details',
    () async {
      final broken = XtreamAccounts(
        _BrokenVault(),
        (_) => throw StateError('no network'),
        now: DateTime.now,
        detailedStorageErrors: true,
      );
      addTearDown(broken.cancel);
      await expectLater(
        broken.restore(),
        throwsA(
          isA<LoginStorageError>()
              .having((error) => error.code, 'fallback', 'SI199')
              .having(
                (error) => error.toString(),
                'redaction',
                isNot(contains('private detail')),
              ),
        ),
      );
    },
  );

  test('host vault diagnostics keep stage and cause separate from sign-in rejection', () async {
    final host = XtreamAccounts(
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
      detailedStorageErrors: true,
    );
    addTearDown(host.cancel);
    Matcher code(String value) => throwsA(
      isA<LoginStorageError>()
          .having((e) => e.code, 'code', value)
          .having(
            (e) => e.toString(),
            'redacted',
            isNot(matches('secret|synthetic|example')),
          ),
    );
    for (final entry in {
      VaultFailure.denied: '01',
      VaultFailure.inaccessible: '02',
      VaultFailure.invalid: '03',
      VaultFailure.failed: '05',
      VaultFailure.closed: '06',
    }.entries) {
      store.failure = entry.key;
      await expectLater(host.restore(), code('SI1${entry.value}'));
    }
    store.failure = VaultFailure.denied;
    await expectLater(host.authenticate(login), code('SI201'));
    expect(requests, 0);
    store.failure = VaultFailure.missing;
    await expectLater(host.restore(), code('SI104'));
    store.failure = null;
    await vault.replace(
      ProviderCredentials(
        login.server.toString(),
        login.username,
        login.password,
      ),
    );
    expect(await host.restore(), isTrue);
    store.failure = VaultFailure.denied;
    await expectLater(host.authenticate(login), code('SI301'));
    expect(requests, 1);
    await expectLater(vault.clear(), throwsA(VaultFailure.cleanupRequired));
    await expectLater(host.restore(), code('SI407'));
    store.failure = null;
    expect(await host.restore(), isFalse);
    final codes = {
      for (final step in LoginStorageStep.values)
        for (final cause in LoginStorageCause.values)
          LoginStorageError(step, cause).code,
    };
    expect(
      codes,
      hasLength(
        LoginStorageStep.values.length * LoginStorageCause.values.length,
      ),
    );
    expect(codes, everyElement(matches(r'^SI[1-4][0-9]{2}$')));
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

  Future<AccountChange> change(
    Login input, {
    String? origin,
    Future<bool> Function()? confirm,
    ClearAccount? clear,
    bool Function()? current,
  }) => accounts.change(
    input.validate(),
    approvedOrigin: origin,
    confirmReplacement: confirm ?? () => fail('unexpected replacement'),
    current: current ?? () => true,
    committing: () {},
    clear: clear ?? () => fail('unexpected cleanup'),
  );

  const rotated = Login('https://TV.example:8443/path', 'synthetic', 'next');
  const replacement = Login('tv.example:8443/path/', 'Synthetic', 'next');

  test(
    'canonical server and exact username retain the same library and vault',
    () async {
      await accounts.authenticate(login);
      final id = accounts.library!.id;
      final guide = GuideAddress('https://guide.invalid/');
      final pin = PinVerifier(
        base64Encode(List.filled(16, 1)),
        base64Encode(List.filled(32, 2)),
        1,
      );
      await vault.replace(guide);
      await vault.replace(pin);
      expect(await change(rotated), AccountChange.rotated);
      expect(accounts.library!.id, id);
      expect(
        (await vault.read(VaultKey.login)).password == rotated.password,
        isTrue,
      );
      expect(await vault.read(VaultKey.guide), same(guide));
      expect(await vault.read(VaultKey.verifier), same(pin));

      expect(
        await change(
          replacement,
          confirm: () async {
            expect(requests, 3);
            expect(accounts.library!.id, id);
            return true;
          },
          clear: () async {
            expect(() => accounts.activePolicy, throwsA(SignInFailure.storage));
            await vault.clear();
          },
        ),
        AccountChange.replaced,
      );
      expect(accounts.library!.id == id, isFalse);
      expect(
        (await vault.read(VaultKey.login)).library!.id == accounts.library!.id,
        isTrue,
      );
      await expectLater(
        vault.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
      await expectLater(
        vault.read(VaultKey.verifier),
        throwsA(VaultFailure.missing),
      );
    },
  );

  test('failed edits and dismissed or stale confirmation preserve a working account', () async {
    await accounts.authenticate(login);
    final saved = await vault.read(VaultKey.login);
    final policy = accounts.activePolicy;
    respond = (_) => _response('{"user_info":{"auth":0}}');
    await expectLater(change(replacement), throwsA(SignInFailure.rejected));
    expect(requests, 2);
    respond = (_) => _response(active);
    for (final address in [
      'other.invalid',
      'tv.example:8443/other',
      'tv.example/path',
    ]) {
      await expectLater(
        change(
          Login(address, login.username, 'next'),
          confirm: () async => false,
        ),
        throwsA(EditIssue.cancelled),
      );
    }
    var valid = true;
    await expectLater(
      change(
        replacement,
        current: () => valid,
        confirm: () async {
          valid = false;
          return true;
        },
      ),
      throwsA(EditIssue.cancelled),
    );
    respond = (_) {
      store.failure = VaultFailure.denied;
      return _response(active);
    };
    await expectLater(change(rotated), throwsA(EditIssue.readDenied));
    store.failure = null;
    expect(await vault.read(VaultKey.login), same(saved));
    expect(accounts.activePolicy, same(policy));
  });

  test(
    'cancellation during validation prevents a delayed login write',
    () async {
      await accounts.authenticate(login);
      final saved = await vault.read(VaultKey.login);
      final started = Completer<void>();
      final response = Completer<NetworkResponse>();
      respond = (_) {
        started.complete();
        return response.future;
      };
      final check = expectLater(change(rotated), throwsA(EditIssue.cancelled));
      await started.future;
      accounts.cancel();
      response.complete(_response(active));
      await check;
      expect(await vault.read(VaultKey.login), same(saved));
    },
  );

  test(
    'edits reject stale credentials and an unapproved HTTP target',
    () async {
      await accounts.authenticate(login);
      const unsafe = Login('http://test.invalid', 'synthetic', 'next');
      await expectLater(
        change(unsafe, origin: 'http://other.invalid'),
        throwsA(EditIssue.redirect),
      );
      expect(requests, 1);
      final other = ProviderCredentials(
        login.server.toString(),
        login.username,
        'elsewhere',
        library: accounts.library,
      );
      respond = (_) async {
        await vault.replace(other);
        return _response(active);
      };
      await expectLater(change(rotated), throwsA(EditIssue.changed));
      expect(await vault.read(VaultKey.login), same(other));
    },
  );

  test(
    'password write failures are distinct and retain the working login',
    () async {
      await accounts.authenticate(login);
      final saved = await vault.read(VaultKey.login);
      final policy = accounts.activePolicy;
      for (final (failure, code) in [
        (VaultFailure.denied, 'AC303'),
        (VaultFailure.inaccessible, 'AC310'),
        (VaultFailure.failed, 'AC304'),
        (VaultFailure.invalid, 'AC312'),
        (VaultFailure.closed, 'AC314'),
        (VaultFailure.cleanupRequired, 'AC313'),
        (VaultFailure.missing, 'AC311'),
      ]) {
        await expectLater(
          accounts.change(
            rotated.validate(),
            approvedOrigin: null,
            confirmReplacement: () => fail('unexpected confirmation'),
            current: () => true,
            committing: () {
              store.failure = failure;
            },
            clear: () => fail('unexpected cleanup'),
          ),
          throwsA(isA<EditIssue>().having((issue) => issue.code, 'code', code)),
        );
        store.failure = null;
        expect(await vault.read(VaultKey.login), same(saved));
        expect(accounts.activePolicy, same(policy));
      }
    },
  );

  test('network failure can never masquerade as bad credentials', () async {
    await accounts.authenticate(login);
    final saved = await vault.read(VaultKey.login);
    for (final (failure, code) in [
      (NetworkFailure.offline, 'AC111'),
      (NetworkFailure.timeout, 'AC112'),
      (NetworkFailure.interrupted, 'AC113'),
      (NetworkFailure.invalidResponse, 'AC114'),
      (NetworkFailure.closed, 'AC115'),
      (NetworkFailure.refused, 'AC107'),
      (NetworkFailure.tls, 'AC106'),
      (NetworkFailure.cancelled, 'AC109'),
    ]) {
      respond = (_) => throw failure;
      await expectLater(
        change(rotated),
        throwsA(isA<EditIssue>().having((issue) => issue.code, 'code', code)),
      );
      expect(await vault.read(VaultKey.login), same(saved));
    }
  });

  test(
    'post-erasure failure publishes neither scope and allows clean setup',
    () async {
      await accounts.authenticate(login);
      await expectLater(
        change(
          replacement,
          confirm: () async => true,
          clear: () async {
            await vault.clear();
            store.failure = VaultFailure.denied;
          },
        ),
        throwsA(EditIssue.writeDenied),
      );
      expect(() => accounts.activePolicy, throwsA(SignInFailure.storage));
      expect(accounts.library, isNull);
      store.failure = null;
      expect(await accounts.restore(), isFalse);
    },
  );
}
