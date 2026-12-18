import 'dart:io';
import 'dart:typed_data';

/// Pin the simulated public destination to the loopback fixture. Reject
/// every other outbound connection, even if the transport regresses.
final class FixtureOnly extends IOOverrides {
  FixtureOnly(this.origin, this.media);
  final Uri origin, media;
  int pinned = 0;
  @override
  Future<ConnectionTask<Socket>> socketStartConnect(
    dynamic address,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
  }) {
    if (address is InternetAddress &&
        address.address == media.host &&
        port == media.port) {
      pinned++;
    } else if (address.toString() != origin.host || port != origin.port) {
      throw StateError('Unpinned destination');
    }
    return super.socketStartConnect(InternetAddress.loopbackIPv4, port);
  }
}

Uri fixtureDestination(int port) => Uri(
  scheme: 'http',
  host: InternetAddress.fromRawAddress(Uint8List.fromList([93, 184, 216, 34]))
      .address,
  port: port,
  path: '/ticket',
);
