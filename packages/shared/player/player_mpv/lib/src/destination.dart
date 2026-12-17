import 'dart:io';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';

bool publicMediaAddress(InternetAddress address) =>
    publicNetworkAddress(address.rawAddress);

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
