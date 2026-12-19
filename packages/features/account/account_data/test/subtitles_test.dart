import 'dart:async';
import 'dart:convert';

import 'package:account_data/subtitles.dart';
import 'package:account_domain/subtitles.dart';
import 'package:network_core/network_core.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final _now = DateTime.utc(2030);
final _valid = OpenSubtitlesSession('synthetic', DateTime.utc(2031));
const _input = SubtitleLogin('demo', 'synthetic-input');

class _Auth implements SubtitleAuthenticator {
  Object? failure;
  OpenSubtitlesSession grant = _valid;
  Completer<OpenSubtitlesSession>? delayed;
  int calls = 0, cancels = 0;

  @override
  Future<OpenSubtitlesSession> authenticate(SubtitleLogin login) async {
    calls++;
    if (failure case final reason?) throw reason;
    if (delayed case final pending?) return pending.future;
    return grant;
  }

  @override
  void cancel() {
    cancels++;
    throw StateError('sensitive-cancel');
  }
}

// A pending reply with no request or transport. Cancellation deliberately
// leaves headers and body controllable so tests can inject stale completions.
class _PendingReply implements NetworkCall {
  final headers = Completer<NetworkResponse>();
  int cancels = 0;

  @override
  NetworkRefusal? get refusal => null;

  @override
  Future<NetworkResponse> get response => headers.future;

  @override
  void cancel() {
    cancels++;
    throw StateError('private-cleanup-marker');
  }

  void reply({
    int status = 200,
    List<String> encodings = const [],
    List<String> lengths = const [],
    List<String> types = const ['application/json; charset=UTF-8'],
    String json = '{"status":200,"token":"private-token-marker"}',
    Stream<List<int>>? stream,
  }) => headers.complete(
    NetworkResponse(
      status,
      NetworkHeaders({
        'Content-Type': types,
        if (encodings.isNotEmpty) 'Content-Encoding': encodings,
        if (lengths.isNotEmpty) 'Content-Length': lengths,
        if (status >= 300 && status < 400)
          'Location': ['private-location-marker'],
      }),
      stream ?? Stream.value(utf8.encode(json)),
    ),
  );
}

class _ReceivingAuth implements SubtitleAuthenticator {
  final call = _PendingReply();
  DateTime expiry = _now.add(const Duration(hours: 1));
  Duration timeout = const Duration(seconds: 10);
  late final OpenSubtitlesLoginResponse receiver;

  @override
  Future<OpenSubtitlesSession> authenticate(SubtitleLogin _) {
    receiver = OpenSubtitlesLoginResponse(
      call,
      expiresAt: expiry,
      now: () => _now,
      timeout: timeout,
    );
    return receiver.result;
  }

  @override
  void cancel() => receiver.cancel();
}

Matcher _fails(String code) => throwsA(
  isA<SubtitleFailure>().having(
    (error) => error.toString(),
    'redacted diagnostic',
    code,
  ),
);

void main() {
  late FakeVaultStore store;
  late VaultAccount id;
  late CredentialVault vault;
  late _Auth auth;
  late StoredSubtitleAccount repository;
  setUp(() {
    store = FakeVaultStore();
    id = VaultAccount.generate();
    vault = store.open(id);
    auth = _Auth();
    repository = StoredSubtitleAccount(vault, () => _now, authenticator: auth);
  });

  test(
    'unconfigured sessions cannot sign in, but can inspect and disconnect',
    () async {
      final disabled = StoredSubtitleAccount(vault, () => _now);
      expect(disabled.configured, isFalse);
      expect(await disabled.expiry(), isNull);
      await expectLater(disabled.connect(_input, () {}), _fails('OS301'));
      await vault.replace(_valid);
      expect(await disabled.expiry(), _valid.expiresAt);
      await disabled.disconnect();
      expect(await disabled.expiry(), isNull);
    },
  );

  test(
    'commit failures preserve the operation without retiring the saved grant',
    () async {
      await vault.replace(_valid);
      for (final (cause, suffix) in <(Object, String)>[
        (SubtitleCause.busy, '04'),
        (SubtitleCause.denied, '22'),
        (SubtitleCause.storage, '23'),
        (SubtitleCause.invalid, '24'),
        (SubtitleCause.cleanup, '25'),
        (StateError('private-marker'), '99'),
      ]) {
        final guarded = StoredSubtitleAccount(
          vault,
          () => _now,
          authenticator: auth,
          commit: (_) async => throw cause,
        );
        var retired = false;
        void retire() => retired = true;
        await expectLater(
          guarded.connect(_input, retire),
          _fails('OS4$suffix'),
        );
        await expectLater(guarded.disconnect(retire), _fails('OS5$suffix'));
        expect(retired, isFalse);
        expect(await vault.read(VaultKey.openSubtitles), same(_valid));
      }
    },
  );

  test('successful session persists independently across restart', () async {
    final provider = ProviderCredentials(
      'https://example.invalid',
      'provider',
      'separate',
    );
    await vault.replace(provider);
    var committing = false;
    final result = await repository.connect(_input, () => committing = true);
    expect(result, _valid.expiresAt);
    expect(committing, isTrue);
    expect(auth.calls, 1);
    vault.close();
    final reopened = store.open(id);
    final fresh = StoredSubtitleAccount(reopened, () => _now);
    expect(await fresh.expiry(), _valid.expiresAt);
    await fresh.disconnect();
    expect(await fresh.expiry(), isNull);
    expect(await reopened.read(VaultKey.login), same(provider));
  });

  test(
    'late authentication or late failure cannot write after cancellation',
    () async {
      for (final error in [true, false]) {
        final attempt = auth.delayed = Completer<OpenSubtitlesSession>();
        final result = repository.connect(
          _input,
          () => fail('unexpected commit'),
        );
        await expectLater(repository.connect(_input, () {}), _fails('OS304'));
        repository.cancel();
        await expectLater(result, _fails('OS303'));
        if (error) {
          attempt.completeError(StateError('sensitive-late'));
        } else {
          attempt.complete(_valid);
        }
        await Future<void>.delayed(Duration.zero);
        expect(await repository.expiry(), isNull);
      }
      expect(auth.cancels, 2);
    },
  );

  test(
    'refusal, expiry and unexpected errors preserve the saved session',
    () async {
      await vault.replace(_valid);
      final cases = <Object, String>{
        SubtitleCause.rejected: 'OS305',
        SubtitleCause.limited: 'OS306',
        SubtitleCause.malformed: 'OS307',
        SubtitleCause.expired: 'OS308',
        SubtitleCause.refused: 'OS309',
        SubtitleCause.tls: 'OS310',
        SubtitleCause.offline: 'OS311',
        SubtitleCause.timeout: 'OS312',
        SubtitleCause.closed: 'OS313',
        SubtitleCause.interrupted: 'OS314',
        SubtitleCause.invalidResponse: 'OS315',
        SubtitleCause.server: 'OS316',
        SubtitleCause.forbidden: 'OS317',
        StateError('sensitive-error'): 'OS399',
      };
      for (final entry in cases.entries) {
        auth.failure = entry.key;
        await expectLater(
          repository.connect(_input, () => fail('unexpected write')),
          _fails(entry.value),
        );
      }
      auth.failure = null;
      auth.grant = OpenSubtitlesSession('expired', _now);
      await expectLater(
        repository.connect(_input, () => fail('expired')),
        _fails('OS308'),
      );
      await expectLater(
        repository.connect(const SubtitleLogin('', ''), () {}),
        _fails('OS302'),
      );
      expect(auth.calls, cases.length + 1);
      expect(await vault.read(VaultKey.openSubtitles), same(_valid));
    },
  );

  for (final entry in const {
    VaultFailure.missing: '20',
    VaultFailure.inaccessible: '21',
    VaultFailure.denied: '22',
    VaultFailure.failed: '23',
    VaultFailure.invalid: '24',
    VaultFailure.cleanupRequired: '25',
    VaultFailure.closed: '26',
  }.entries) {
    test(
      'storage preserves ${entry.key.name} at read, save and removal',
      () async {
        final original = OpenSubtitlesSession('old', DateTime.utc(2029));
        await vault.replace(original);
        store.failure = entry.key;
        if (entry.key == VaultFailure.missing) {
          expect(await repository.expiry(), isNull);
        } else {
          await expectLater(repository.expiry(), _fails('OS1${entry.value}'));
        }
        await expectLater(
          repository.connect(_input, () {}),
          _fails('OS4${entry.value}'),
        );
        await expectLater(repository.disconnect(), _fails('OS5${entry.value}'));
        store.failure = null;
        expect(await vault.read(VaultKey.openSubtitles), same(original));
      },
    );
  }

  group('receive a pending subtitle login reply', () {
    late _ReceivingAuth receiving;
    void attach() {
      receiving = _ReceivingAuth();
      repository = StoredSubtitleAccount(
        vault,
        () => _now,
        authenticator: receiving,
      );
    }

    setUp(() async {
      await vault.replace(_valid);
      attach();
    });

    Future<void> failsWithoutWrite(String code) async {
      await expectLater(
        repository.connect(_input, () => fail('unexpected commit')),
        _fails(code),
      );
      expect(receiving.call.cancels, 1);
      expect(await vault.read(VaultKey.openSubtitles), same(_valid));
    }

    test(
      'split UTF-8 stores only token and the independent UTC expiry',
      () async {
        final provider = ProviderCredentials(
          'https://example.invalid',
          'viewer',
          'synthetic',
        );
        await vault.replace(provider);
        final body = utf8.encode(
          jsonEncode({
            'status': 200,
            'token': 'private-token-marker',
            'user': {'name': 'private-viewer-🎬'},
            'base_url': 'private-location-marker',
          }),
        );
        receiving.call.reply(
          stream: Stream.fromIterable(body.map((byte) => [byte])),
        );
        var commits = 0;
        final expiry = await repository.connect(_input, () => commits++);
        expect(commits, 1);
        expect(expiry, receiving.expiry);
        expect(expiry.isUtc, isTrue);
        expect(receiving.call.cancels, 1);
        vault.close();
        final reopened = store.open(id);
        addTearDown(reopened.close);
        final grant = await reopened.read(VaultKey.openSubtitles);
        expect(grant.token, 'private-token-marker');
        expect(grant.expiresAt, expiry);
        expect(await reopened.read(VaultKey.login), same(provider));
        expect(grant.toString(), '[redacted]');
        expect(receiving.receiver.toString(), isNot(contains('private-')));
      },
    );

    test(
      'HTTP failures and redirects never consume or trust a grant body',
      () async {
        for (final entry in const {
          204: 'OS315',
          301: 'OS309',
          302: 'OS309',
          307: 'OS309',
          308: 'OS309',
          400: 'OS315',
          401: 'OS305',
          403: 'OS317',
          408: 'OS312',
          429: 'OS306',
          503: 'OS316',
          504: 'OS312',
          600: 'OS315',
        }.entries) {
          attach();
          final body = StreamController<List<int>>(
            onListen: () => fail('unexpected body read'),
          );
          receiving.call.reply(status: entry.key, stream: body.stream);
          await failsWithoutWrite(entry.value);
          unawaited(body.close());
        }
      },
    );

    test('only a single UTF-8 JSON content type is accepted', () async {
      for (final types in const <List<String>>[
        [],
        ['text/html'],
        ['application/json; charset=latin1'],
        ['application/json', 'application/json'],
      ]) {
        attach();
        receiving.call.reply(types: types);
        await failsWithoutWrite('OS315');
      }
    });

    test(
      'ambiguous, rejected and malformed bodies leave the old grant intact',
      () async {
        for (final json in [
          'private-payload-marker',
          '[]',
          '{}',
          '{"status":200}',
          '{"status":401,"token":"private-token-marker"}',
          '{"status":"200","token":"t"}',
          '{"status":200.0,"token":"t"}',
          '{"status":200,"error":"private-error-marker","token":"t"}',
          '{"status":200,"expires_at":0,"token":"t"}',
          '{"status":401,"status":200,"token":"t"}',
          '{"status":200,"token":"first","token":"second"}',
          r'{"status":200,"tok\u0065n":"first","token":"second"}',
          '{"status":200,"token":"t","user":{"token":"shadow"}}',
          '{"status":200,"token":null}',
          '{"status":200,"token":123}',
          '{"status":200,"token":""}',
          '{"status":200,"token":"bad token"}',
          r'{"status":200,"token":"bad\r\ntoken"}',
          '{"status":200,"token":"bad:token"}',
          jsonEncode({'status': 200, 'token': 'x' * (16 * 1024 + 1)}),
        ]) {
          attach();
          receiving.call.reply(json: json);
          await failsWithoutWrite('OS307');
        }
        attach();
        receiving.call.reply(stream: Stream.value([255]));
        await failsWithoutWrite('OS307');
        attach();
        receiving.call.reply(
          stream: Stream.value([
            ...utf8.encode('{"status":200,"token":"'),
            256 + 65,
            ...utf8.encode('"}'),
          ]),
        );
        await failsWithoutWrite('OS307');
      },
    );

    test(
      'declared length cannot be ambiguous or contradict the body',
      () async {
        for (final values in const [
          ['1', '2'],
          ['-1'],
          ['abc'],
          ['100'],
        ]) {
          attach();
          receiving.call.reply(lengths: values);
          await failsWithoutWrite('OS315');
        }
        attach();
        receiving.call.reply(lengths: ['65537']);
        await failsWithoutWrite('OS307');
      },
    );

    test(
      'a login field returned as a token cannot replace the saved grant',
      () async {
        for (final field in [_input.username, _input.password]) {
          attach();
          receiving.call.reply(
            json: jsonEncode({'status': 200, 'token': field}),
          );
          await failsWithoutWrite('OS307');
        }
      },
    );

    test(
      'only identity encoding permits length checks against delivered bytes',
      () async {
        for (final values in const [
          ['gzip'],
          ['br'],
          ['identity', 'identity'],
          [''],
        ]) {
          attach();
          receiving.call.reply(encodings: values);
          await failsWithoutWrite('OS315');
        }
        attach();
        receiving.call.reply(encodings: ['identity'], lengths: ['100']);
        await failsWithoutWrite('OS315');
      },
    );

    test('body bound counts all chunks and stops a stalled stream', () async {
      final body = StreamController<List<int>>();
      receiving.call.reply(stream: body.stream);
      body.add(List.filled(64 * 1024, 32));
      body.add([32]);
      await failsWithoutWrite('OS307');
      expect(body.hasListener, isFalse);
      await body.close();
    });

    test('accepts a complete grant exactly at the local limits', () async {
      final token = 'x' * (16 * 1024);
      final body = jsonEncode({'status': 200, 'token': token})
          .padRight(64 * 1024);
      receiving.call.reply(
        json: body,
        lengths: [body.length.toString()],
        encodings: ['Identity'],
      );
      receiving.expiry = _now.add(const Duration(days: 1)).toLocal();
      final expiry = await repository.connect(_input, () {});
      expect(expiry, receiving.expiry.toUtc());
      expect((await vault.read(VaultKey.openSubtitles)).token, token);
    });

    test(
      'cancelling the consumer itself absorbs a late transport failure',
      () async {
        final receiver = OpenSubtitlesLoginResponse(
          receiving.call,
          expiresAt: receiving.expiry,
          now: () => _now,
        );
        final result = expectLater(
          receiver.result,
          throwsA(SubtitleCause.cancelled),
        );
        receiver.cancel();
        receiver.cancel();
        await result;
        receiving.call.headers.completeError(StateError('private-late-marker'));
        await Future<void>.delayed(Duration.zero);
        expect(receiving.call.cancels, 1);
      },
    );

    test('a trusted expiry must be current and bounded', () async {
      receiving.expiry = _now;
      receiving.call.reply();
      await failsWithoutWrite('OS308');
      attach();
      receiving.expiry = _now.add(const Duration(days: 2));
      receiving.call.reply();
      await failsWithoutWrite('OS307');
    });

    test(
      'transport errors stay distinct and private at either stage',
      () async {
        final errors = <Object, String>{
          NetworkFailure.refused: 'OS309',
          NetworkFailure.tls: 'OS310',
          NetworkFailure.offline: 'OS311',
          NetworkFailure.timeout: 'OS312',
          NetworkFailure.cancelled: 'OS303',
          NetworkFailure.closed: 'OS313',
          NetworkFailure.interrupted: 'OS314',
          NetworkFailure.invalidResponse: 'OS315',
          StateError('private-transport-marker'): 'OS399',
        };
        for (final entry in errors.entries) {
          attach();
          receiving.call.headers.completeError(entry.key);
          await failsWithoutWrite(entry.value);
          attach();
          receiving.call.reply(stream: Stream.error(entry.key));
          await failsWithoutWrite(entry.value);
        }
      },
    );

    for (final cancel in [true, false]) {
      final action = cancel ? 'cancellation' : 'timeout';
      final code = cancel ? 'OS303' : 'OS312';
      test(
        '$action discards late headers and releases the pending call',
        () async {
          if (!cancel) receiving.timeout = const Duration(milliseconds: 200);
          final done = failsWithoutWrite(code);
          if (cancel) repository.cancel();
          await done;
          receiving.call.reply();
          await Future<void>.delayed(Duration.zero);
          expect(await vault.read(VaultKey.openSubtitles), same(_valid));
          expect(receiving.call.cancels, 1);
        },
      );

      test('$action aborts a body even after a complete JSON chunk', () async {
        if (!cancel) receiving.timeout = const Duration(milliseconds: 200);
        final listening = Completer<void>();
        final body = StreamController<List<int>>(onListen: listening.complete);
        receiving.call.reply(stream: body.stream);
        final done = failsWithoutWrite(code);
        await listening.future;
        body.add(utf8.encode('{"status":200,"token":"private-token-marker"}'));
        await Future<void>.delayed(Duration.zero);
        if (cancel) repository.cancel();
        await done;
        expect(body.hasListener, isFalse);
        await body.close();
        expect(await vault.read(VaultKey.openSubtitles), same(_valid));
      });
    }
  });
}
