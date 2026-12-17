/// Application HTTP contract. No platform, provider or vendor dependencies.
library;

export 'src/client.dart'
    show NetworkCall, NetworkClient, NetworkTransport, ScopedNetworkClient;
export 'src/model.dart';
export 'src/origin_policy.dart' show OriginPolicy, publicNetworkAddress;
