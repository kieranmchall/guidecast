import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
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
    PlayerEngine Function(OriginPolicy) createPlayer = createMpvPlayer,
    NetworkClient Function(OriginPolicy) connect = createNetworkClient,
  }) {
    final database = openDatabase(databasePath);
    try {
      final vault = openVault(account);
      try {
        final network = connect(origins);
        try {
          return GuidecastSession._(
            origins,
            network,
            vault,
            database,
            createPlayer(origins),
          );
        } catch (_) {
          network.close();
          rethrow;
        }
      } catch (_) {
        vault.close();
        rethrow;
      }
    } catch (_) {
      database.close();
      rethrow;
    }
  }

  GuidecastSession._(
    this.origins,
    this.network,
    this.vault,
    this.database,
    this.player,
  );

  final OriginPolicy origins;
  final NetworkClient network;
  final CredentialVault vault;
  final LocalDatabase database;
  final PlayerEngine player;
  late final playback = PlaybackSession(
    XtreamLive(player, vault, origins, database, interactive: true),
  );

  void close() {
    playback.dispose();
    player.dispose();
    vault.close();
    network.close();
    database.close();
  }
}
