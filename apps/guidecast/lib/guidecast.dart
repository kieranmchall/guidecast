import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

/// Composition root for the active session. A replacement disposes this scope
/// before constructing another with the new account's consent.
final class GuidecastSession {
  factory GuidecastSession(
    OriginPolicy origins, {
    required VaultAccount account,
    required String databasePath,
    LocalDatabase Function(String) openDatabase = openLocalDatabase,
    CredentialVault Function(VaultAccount) openVault = createCredentialVault,
    NetworkClient Function(OriginPolicy) connect = createNetworkClient,
  }) {
    final database = openDatabase(databasePath);
    try {
      final vault = openVault(account);
      try {
        return GuidecastSession._(origins, connect(origins), vault, database);
      } catch (_) {
        vault.close();
        rethrow;
      }
    } catch (_) {
      database.close();
      rethrow;
    }
  }

  GuidecastSession._(this.origins, this.network, this.vault, this.database);

  final OriginPolicy origins;
  final NetworkClient network;
  final CredentialVault vault;
  final LocalDatabase database;

  void close() {
    vault.close();
    network.close();
    database.close();
  }
}
