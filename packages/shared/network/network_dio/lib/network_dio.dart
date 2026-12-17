import 'package:network_core/network_core.dart';

import 'src/transport.dart';

/// Isolate anonymous image requests. Use platform certificate and hostname
/// verification unchanged. Never attach a logging interceptor.
NetworkClient createNetworkClient(
  OriginPolicy policy, {
  NetworkLimits? limits,
}) {
  final config = limits ?? NetworkLimits();
  return ScopedNetworkClient(DioTransport(config), policy, config);
}
