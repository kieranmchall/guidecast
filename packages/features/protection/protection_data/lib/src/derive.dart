import 'dart:convert';

import 'package:crypto/crypto.dart';

/// PBKDF2-HMAC-SHA256, one 32-byte output block (RFC 8018 section 5.2).
List<int> derive(String pin, List<int> salt, int iterations) {
  final prf = Hmac(sha256, utf8.encode(pin));
  var u = prf.convert([...salt, 0, 0, 0, 1]).bytes;
  final result = u.toList();
  for (var round = 1; round < iterations; round++) {
    u = prf.convert(u).bytes;
    for (var i = 0; i < result.length; i++) {
      result[i] ^= u[i];
    }
  }
  return result;
}
