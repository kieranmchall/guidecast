import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';

/// Composition root for the active session. A replacement disposes this scope
/// before constructing another with the new account's consent.
final class GuidecastSession {
  GuidecastSession(
    this.origins, {
    NetworkClient Function(OriginPolicy) connect = createNetworkClient,
  }) : network = connect(origins);

  final OriginPolicy origins;
  final NetworkClient network;

  void close() => network.close();
}
