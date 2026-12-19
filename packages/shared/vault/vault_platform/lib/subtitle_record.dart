import 'dart:convert';

import 'package:vault_core/vault_core.dart';

/// Decode an already-read subtitle record. Native storage failures are
/// reported separately, before this boundary. Never expose decoder input.
OpenSubtitlesSession decodeSubtitleRecord(List<int> bytes) {
  try {
    if (jsonDecode(utf8.decode(bytes)) case [String token, int expiry]) {
      return OpenSubtitlesSession(
        token,
        DateTime.fromMicrosecondsSinceEpoch(expiry, isUtc: true),
      );
    }
  } catch (_) {
    // Malformed encoding, invalid token or out-of-range expiry.
  }
  throw VaultFailure.invalid;
}
