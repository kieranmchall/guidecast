import 'dart:async';

import 'package:account_data/subtitles.dart';
import 'package:account_domain/subtitles.dart';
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
}
