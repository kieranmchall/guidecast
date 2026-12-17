import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

/// Composition root for the active session. A replacement disposes this scope
/// before constructing another with the new account's consent.
final class GuidecastSession {
  GuidecastSession(
    this.origins, {
    required VaultAccount account,
    CredentialVault Function(VaultAccount) openVault = createCredentialVault,
    NetworkClient Function(OriginPolicy) connect = createNetworkClient,
  }) : network = connect(origins),
       vault = openVault(account);

  final OriginPolicy origins;
  final NetworkClient network;

  final CredentialVault vault;

  void close() {
    vault.close();
    network.close();
  }
}
