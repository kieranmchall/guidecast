import 'dart:async';

import 'package:account_data/subtitles.dart' show SubtitleAuthenticator;
import 'package:account_domain/subtitles.dart' show SubtitleCause;
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/subtitle_matching.dart'
    show SubtitleSearchProblem;
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

/// A trusted, library-local set of prepared files. Both operations must be
/// synchronous and free of I/O. A new session needs its own source.
abstract interface class PreparedSubtitleSource {
  /// Return only the exact requested bytes, or null if unavailable.
  List<int>? resolve(String digest);

  /// Retire all prepared files and pending additions before a grant changes.
  void invalidate();
}

// A private snapshot can outlive its host. A late relock or shutdown from
// that host must never clear the replacement session's approved snapshot.
final class _OwnedSubtitleArchive implements SubtitleArchive {
  _OwnedSubtitleArchive(this.database, this.archive);
  final LocalDatabase database;
  final SubtitleArchive archive;

  bool cleanupPending = false;

  @override
  void clear() {
    cleanupPending = true;
    clearOwnedSubtitleArchive(database, archive.clear);
    cleanupPending = false;
  }

  @override
  List<int>? read(String slot) => archive.read(slot);
  @override
  void write(String slot, List<int> bytes) => archive.write(slot, bytes);
  @override
  void remove(String slot) => archive.remove(slot);
}

/// Composition root for the active session. A replacement disposes this scope
/// before constructing another with the new account's consent.
final class GuidecastSession {
  factory GuidecastSession(
    OriginPolicy origins, {
    required VaultAccount account,
    required String databasePath,
    LocalDatabase Function(String) openDatabase = openLocalDatabase,
    CredentialVault Function(VaultAccount) openVault = createCredentialVault,
    PlayerEngine Function(OriginPolicy)? createPlayer,
    MpvDiagnostics? diagnostics,
    SubtitleAuthenticator? subtitleAuthenticator,
    SubtitleSearchAdapter? subtitleSearch,
    SubtitleDeliveryAdapter? subtitleDelivery,
    PreparedSubtitleSource? preparedSubtitles,
    bool reuseSubtitleDownloads = false,
    SubtitleArchive? subtitleArchive,
    NetworkClient Function(OriginPolicy) connect = createNetworkClient,
  }) {
    final database = openDatabase(databasePath);
    try {
      final archiveSession = beginSubtitleArchiveSession(
        database,
        hasArchive: subtitleArchive != null,
      );
      final archive = subtitleArchive == null
          ? null
          : _OwnedSubtitleArchive(database, subtitleArchive);
      if (archiveSession?.recovered == true) {
        try {
          archive?.clear();
        } catch (_) {
          // The previous links are already gone, even if cleanup fails again.
        }
      }
      final vault = openVault(account);
      try {
        final network = connect(origins);
        try {
          final video = diagnostics ?? MpvDiagnostics();
          final session = GuidecastSession._(
            origins,
            subtitleAuthenticator,
            subtitleSearch,
            subtitleDelivery,
            preparedSubtitles,
            reuseSubtitleDownloads,
            account,
            archive,
            // A host without access to private files cannot acknowledge
            // pending cleanup on behalf of a future authorised adapter.
            archive == null && archiveSession?.recovered == true
                ? null
                : archiveSession?.finish,
            network,
            vault,
            database,
            createPlayer?.call(origins) ??
                createMpvPlayer(origins, diagnostics: video),
          );
          if (createPlayer == null || diagnostics != null) {
            session._observations = _LiveObservations(session, video);
          }
          return session;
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
    this.subtitleAuthenticator,
    this.subtitleSearch,
    this.subtitleDelivery,
    this._preparedSubtitles,
    this.reuseSubtitleDownloads,
    this._account,
    this._subtitleArchive,
    this._finishArchive,
    this.network,
    this.vault,
    this.database,
    this.player,
  );

  final OriginPolicy origins;
  final SubtitleAuthenticator? subtitleAuthenticator;
  final SubtitleSearchAdapter? subtitleSearch;
  final SubtitleDeliveryAdapter? subtitleDelivery;
  final bool reuseSubtitleDownloads;
  final VaultAccount _account;
  final _OwnedSubtitleArchive? _subtitleArchive;
  final void Function()? _finishArchive;
  SessionSubtitleDirectory? _directory;
  PreparedSubtitleSource? _preparedSubtitles;
  bool _changingSubtitles = false, _retiredSubtitles = false;
  bool _hostRevocationPending = false;
  Object _subtitleRevision = Object();

  // A closed directory no longer accepts relock events. Preserve any
  // outstanding revocation when the host takes responsibility again.
  SessionSubtitleDirectory? _activeDirectory() {
    final directory = _directory;
    if (directory == null || !directory.isClosed) return directory;
    if (directory.revocationPending) _hostRevocationPending = true;
    _directory = null;
    return null;
  }

  SessionSubtitleDirectory? openSubtitleDirectory(
    XtreamOnDemandSession onDemand,
    DateTime Function() now,
  ) {
    final directory = _activeDirectory();
    if (_changingSubtitles ||
        _retiredSubtitles ||
        _hostRevocationPending ||
        directory?.revocationPending == true) {
      return null;
    }
    final search = subtitleSearch;
    if (search == null || subtitleAuthenticator == null) return null;
    directory?.close();
    return _directory = SessionSubtitleDirectory(
      onDemand,
      now,
      search,
      delivery: subtitleDelivery,
      reuseDownloads: reuseSubtitleDownloads,
      archive: _subtitleArchive,
      clearInactiveArchive: _subtitleArchive?.clear,
      account: _account,
    );
  }

  List<int>? Function(String digest)? get resolveSubtitle =>
      _preparedSubtitles == null ? null : _resolveSubtitle;

  // Only the session can report revocation. A source cannot impersonate
  // a change of account or permanent retirement by throwing that code.
  List<int>? _resolveSubtitle(String digest) {
    final source = _preparedSubtitles;
    if (source == null) throw SubtitleSearchProblem.sourceRetired;
    if (_changingSubtitles) throw SubtitleSearchProblem.lookupRevoked;
    final revision = _subtitleRevision;
    List<int>? bytes;
    var failed = false;
    try {
      bytes = source.resolve(digest);
    } catch (_) {
      failed = true;
    }
    if (_preparedSubtitles == null) throw SubtitleSearchProblem.sourceRetired;
    if (!identical(revision, _subtitleRevision)) {
      throw SubtitleSearchProblem.lookupRevoked;
    }
    if (failed) throw SubtitleSearchProblem.fileRead;
    return bytes;
  }

  void subtitleAccountChanging(bool changing) {
    _changingSubtitles = changing;
    if (!changing) {
      _directory?.accountChanging(false);
      return;
    }
    try {
      if (_activeDirectory() case final directory?) {
        directory.accountChanging(true);
      } else {
        _revokeWithoutDirectory();
      }
    } catch (error) {
      throw switch (error) {
        DatabaseFailure.invalid => SubtitleCause.archiveInvalid,
        DatabaseFailure.busy => SubtitleCause.archiveBusy,
        DatabaseFailure.closed => SubtitleCause.archiveClosed,
        DatabaseFailure.finished => SubtitleCause.archiveFinished,
        DatabaseFailure.storage => SubtitleCause.archiveStorage,
        DatabaseFailure.migration => SubtitleCause.archiveMigration,
        _ => SubtitleCause.archiveUnknown,
      };
    } finally {
      _invalidatePrepared();
    }
  }

  void _invalidatePrepared() {
    _subtitleRevision = Object();
    try {
      _preparedSubtitles?.invalidate();
    } catch (_) {
      // Never reuse a source that failed to retire the previous grant.
      _preparedSubtitles = null;
    }
  }

  void revokeSubtitleAccess({bool deferCleanupFailure = false}) {
    if (_retiredSubtitles) return;
    try {
      if (_activeDirectory() case final directory?) {
        directory.revokeAccess();
      } else {
        _revokeWithoutDirectory();
      }
    } catch (_) {
      // Pending revocation already blocks reuse. A failed archive write
      // must not mask the PIN result or interrupt an unrestricted tune.
      final pending =
          _hostRevocationPending || _directory?.revocationPending == true;
      if (!deferCleanupFailure || !pending) rethrow;
    } finally {
      _invalidatePrepared();
    }
  }

  // A previous launch may have approved reuse with a different configuration.
  void _revokeWithoutDirectory() {
    try {
      _hostRevocationPending = true;
      database.subtitleChoices.revokeArchive();
      _hostRevocationPending = false;
    } finally {
      try {
        _subtitleArchive?.clear();
      } catch (_) {
        // Durable revocation blocks any copy left by an interrupted flush.
      }
    }
  }

  void clearSubtitleArchive() => _subtitleArchive?.clear();

  void retirePreparedSubtitles() {
    _retiredSubtitles = true;
    _changingSubtitles = true;
    final directory = _activeDirectory();
    if (_hostRevocationPending) {
      try {
        _revokeWithoutDirectory();
      } catch (_) {
        // The caller saw the original failure. Continue closing the vault
        // and database even if this final cleanup attempt also fails.
      }
    }
    directory?.close();
    if (directory?.revocationPending == true) _hostRevocationPending = true;
    _directory = null;
    _invalidatePrepared();
    _preparedSubtitles = null;
  }

  final NetworkClient network;
  final CredentialVault vault;
  final LocalDatabase database;
  final PlayerEngine player;
  late final playback = PlaybackSession(
    XtreamLive(player, vault, origins, database, interactive: true),
  );

  _LiveObservations? _observations;
  void close() {
    retirePreparedSubtitles();
    _observations?.close();
    playback.dispose();
    player.dispose();
    vault.close();
    network.close();
    if (!_hostRevocationPending && _subtitleArchive?.cleanupPending != true) {
      try {
        _finishArchive?.call();
      } on DatabaseFailure {
        // Leaving the marker in place forces recovery on the next launch.
      }
    }
    database.close();
  }
}

/// Only the active live transport associates a channel with a player generation.
/// The adapter clears its fresh-picture counter on each load. The playing
/// notification itself (and a redraw or clock tick) never proves video.
final class _LiveObservations {
  _LiveObservations(this.session, this.diagnostics) {
    diagnostics.onFirstFrame = (generation) {
      if (generation != _generation) return;
      _confirmed = true;
      _record();
    };
    _player = session.player.events.listen((event) {
      if (event case PhaseChanged(phase: PlaybackPhase.opening)) {
        _generation = event.generation;
        _saved = null;
        _confirmed = false;
      } else if (event.generation == _generation) {
        if (event is PlaybackFailed ||
            event is PhaseChanged &&
                (event.phase == PlaybackPhase.stopped ||
                    event.phase == PlaybackPhase.ended)) {
          _generation = null;
        }
      }
    });
    _live = session.playback.states.listen((state) {
      if (state == LiveStatus.playing) _record();
    });
  }
  final GuidecastSession session;
  final MpvDiagnostics diagnostics;
  bool _confirmed = false;
  late final StreamSubscription<PlayerEvent> _player;
  late final StreamSubscription<LiveStatus> _live;
  int? _generation;
  ChannelVideo? _saved;

  void _record() {
    if (!_confirmed || _generation == null) return;
    final live = session.playback;
    final id = live.channelId;
    final video = live.information;
    if (id == null || video == null || video.generation != _generation) return;
    final format = watchedVideo(
      codec: video.codec,
      width: video.width,
      height: video.height,
      fps: video.fps,
    );
    if (format == _saved) return;
    _saved = format;
    try {
      session.database.observeChannel(id, format);
    } on DatabaseFailure {
      // This optional observation must never interrupt or restart playback.
    }
  }

  void close() {
    diagnostics.onFirstFrame = null;
    _generation = null;
    unawaited(_player.cancel());
    unawaited(_live.cancel());
  }
}
