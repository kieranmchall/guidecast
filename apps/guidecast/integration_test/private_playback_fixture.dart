// The routine test executable can target only the synthetic local simulator.
import 'dart:io';
import 'dart:typed_data';

import 'private_playback.dart';

String get simulatedHost =>
    InternetAddress.fromRawAddress(Uint8List.fromList([93, 184, 216, 34]))
        .address;

String get alternateHost => InternetAddress.fromRawAddress(
  InternetAddress(simulatedHost).rawAddress..last ^= 1,
).address;

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  final base = Uri.tryParse(env['XTREAM_BASE_URL'] ?? '');
  if (base == null ||
      base.scheme != 'http' ||
      base.host != '127.0.0.1' ||
      !base.hasPort ||
      base.authority != '127.0.0.1:${base.port}' ||
      env['XTREAM_USERNAME'] != 'example-user' ||
      (env['XTREAM_PASSWORD'] ?? 'example-secret') != 'example-secret') {
    exitCode = 64;
    return;
  }
  await IOOverrides.runWithIOOverrides(
    () => verifyPlayback(args, '0000000000000000000000000000000000000000'),
    _Loopback(base.port),
  );
}

// A delegated address can never dial out from a routine test.
final class _Loopback extends IOOverrides {
  _Loopback(this._port);
  final int _port;

  @override
  Future<ConnectionTask<Socket>> socketStartConnect(
    dynamic address,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
  }) {
    final host = address is InternetAddress ? address.address : address;
    final pinned =
        address is InternetAddress &&
        (host == simulatedHost || host == alternateHost);
    if ((!pinned && host != '127.0.0.1') || port != _port)
      throw Outcome.refused;
    return super.socketStartConnect(InternetAddress.loopbackIPv4, port);
  }
}
