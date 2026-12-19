import 'dart:io';
import 'dart:typed_data';

import 'package:network_core/network_core.dart';

/// Resolve once. Never reconnect by name after the public-address check.
/// Preserve the requested hostname for the platform TLS verifier and SNI.
Future<ConnectionTask<Socket>> connectArtwork(
  Uri uri,
  bool Function() active, {
  Uri? checkedPoster,
  Future<List<InternetAddress>> Function(String) resolve =
      InternetAddress.lookup,
  Future<ConnectionTask<Socket>> Function(InternetAddress, int) connect =
      Socket.startConnect,
}) async {
  if (!active() ||
      (checkedPoster == null
          ? !OriginPolicy().allowsPublicArtwork(uri)
          : checkedPoster != uri))
    throw NetworkFailure.refused;
  final literal = checkedPoster == null
      ? null
      : OriginPolicy.posterAddress(uri.host);
  if (literal != null && !publicNetworkAddress(literal)) {
    throw NetworkRefusal.restrictedLiteral;
  }
  final answers = literal == null
      ? await resolve(uri.host)
      : [InternetAddress.fromRawAddress(Uint8List.fromList(literal))];
  if (answers.isEmpty) throw NetworkRefusal.noAddress;
  if (!answers.every((a) => publicNetworkAddress(a.rawAddress))) {
    throw NetworkRefusal.nonPublicAddress;
  }
  if (!active()) throw NetworkFailure.refused;
  final pending = await connect(answers.first, uri.port);
  Socket? current;
  var cancelled = false;
  Future<Socket> open() async {
    final socket = current = await pending.socket;
    try {
      if (cancelled || !active()) throw NetworkFailure.cancelled;
      if (uri.scheme == 'http') return socket;
      final tls = current = await SecureSocket.secure(socket, host: uri.host);
      if (cancelled || !active()) throw NetworkFailure.cancelled;
      return tls;
    } catch (_) {
      current?.destroy();
      rethrow;
    }
  }

  return ConnectionTask.fromSocket(open(), () {
    cancelled = true;
    current?.destroy();
    pending.cancel();
  });
}
