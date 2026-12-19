import 'dart:convert';

import 'package:account_data/subtitles.dart';
import 'package:account_domain/subtitles.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/subtitle_record.dart';

/// Exercise the platform decoder and repository together without a Keychain.
class _Record implements CredentialVault {
  _Record(this.bytes);
  final List<int>? bytes;

  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) async {
    if (key != VaultKey.openSubtitles) throw StateError('Unexpected slot');
    if (bytes case final record?) return decodeSubtitleRecord(record) as T;
    throw VaultFailure.failed;
  }

  @override
  void close() {}
  @override
  Future<void> replace(VaultSecret candidate) =>
      throw UnsupportedError('read only');
  @override
  Future<void> delete(VaultKey<VaultSecret> key) =>
      throw UnsupportedError('read only');
  @override
  Future<void> clear() => throw UnsupportedError('read only');
}

void main() {
  final expiry = DateTime.utc(2030, 1, 1, 0, 0, 0, 0, 13);
  final micros = expiry.microsecondsSinceEpoch;
  Future<DateTime?> inspect(List<int>? bytes) =>
      StoredSubtitleAccount(_Record(bytes), () => DateTime.utc(2029)).expiry();
  List<int> encode(Object value) => utf8.encode(jsonEncode(value));
  Matcher failure(String code) => throwsA(
    isA<SubtitleFailure>().having((e) => e.toString(), 'safe code', code),
  );

  test('valid subtitle record preserves exact expiry', () async {
    expect(await inspect(encode(['synthetic-marker', micros])), expiry);
  });

  test(
    'malformed records remain distinct from a native read failure',
    () async {
      for (final record in [
        [255],
        utf8.encode('synthetic-marker'),
        encode({'token': 'synthetic-marker'}),
        encode(['synthetic-marker']),
        encode(['synthetic-marker', micros, 'trailing']),
        encode(['synthetic-marker', 'invalid']),
        encode(['synthetic-marker', 0]),
        encode(['synthetic-marker', 9000000000000000000]),
        encode(['synthetic-marker\n', micros]),
        encode(['', micros]),
      ]) {
        await expectLater(inspect(record), failure('OS124'));
      }
      await expectLater(inspect(null), failure('OS123'));
    },
  );
}
