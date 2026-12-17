import 'dart:io';

import 'package:player_core/player_core.dart';

/// Only globally routable unicast addresses. Reject mixed answers, mapped
/// addresses, transition technologies and special-purpose allocations.
bool publicMediaAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  final a = bytes[0], b = bytes[1], c = bytes[2];
  if (bytes.length == 16) {
    return a >= 0x20 &&
        a < 0x40 &&
        !(a == 0x20 &&
            (b == 2 ||
                (b == 1 && (c < 2 || (c == 0x0d && bytes[3] == 0xb8))))) &&
        !(a == 0x3f && (b & 0xf0) == 0xf0);
  }
  return a != 0 &&
      a != 10 &&
      a != 127 &&
      a < 224 &&
      !(a == 100 && b >= 64 && b <= 127) &&
      !(a == 169 && b == 254) &&
      !(a == 172 && b >= 16 && b <= 31) &&
      !(a == 192 &&
          (b == 168 ||
              (b == 0 && (c == 0 || c == 2)) ||
              (b == 88 && c == 99))) &&
      !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
      !(a == 203 && b == 0 && c == 113);
}

/// Pin the socket to the validated answer, preserving the original TLS name.
/// No second hostname lookup between validation and connect.
Future<ConnectionTask<Socket>> connectMedia(
  Uri uri,
  bool Function() active,
) async {
  final literal = InternetAddress.tryParse(uri.host);
  final addresses = literal == null
      ? await InternetAddress.lookup(uri.host)
      : [literal];
  if (addresses.isEmpty || !addresses.every(publicMediaAddress) || !active()) {
    throw PlayerFailure.refused;
  }
  final task = await Socket.startConnect(addresses.first, uri.port);
  Socket? connected;
  var cancelled = false;
  Future<Socket> establish() async {
    final socket = connected = await task.socket;
    try {
      if (cancelled || !active()) throw PlayerFailure.cancelled;
      if (uri.scheme == 'http') return socket;
      final secure = connected = await SecureSocket.secure(
        socket,
        host: uri.host,
      );
      if (cancelled || !active()) throw PlayerFailure.cancelled;
      return secure;
    } catch (_) {
      connected?.destroy();
      rethrow;
    }
  }

  return ConnectionTask.fromSocket(establish(), () {
    cancelled = true;
    connected?.destroy();
    task.cancel();
  });
}
