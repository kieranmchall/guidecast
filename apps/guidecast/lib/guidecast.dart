import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/playback_activity.dart' show IdleActivityFailure;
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
    PlayerEngine Function(OriginPolicy)? createPlayer,
    FocusedPlayback? beginFocusedPlayback,
    MpvDiagnostics? diagnostics,
    NetworkClient Function(OriginPolicy) connect = createNetworkClient,
  }) {
    final database = openDatabase(databasePath);
    try {
      final vault = openVault(account);
      try {
        final network = connect(origins);
        try {
          final video = diagnostics ?? MpvDiagnostics();
          final session = GuidecastSession._(
            origins,
            network,
            vault,
            database,
            createPlayer?.call(origins) ??
                createMpvPlayer(origins, diagnostics: video),
          );
          if (createPlayer == null || diagnostics != null) {
            session._observations = _PlaybackObservations(
              session,
              video,
              beginFocusedPlayback,
            );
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

  // Settings can stay open across focus changes. Publish invalidations only,
  // so a delayed listener always reads the current failure for this session.
  final _activityChanges = StreamController<void>.broadcast();
  Stream<void> get activityChanges => _activityChanges.stream;
  IdleActivityFailure? _activityFailure;
  IdleActivityFailure? get activityFailure => _activityFailure;

  void _reportActivity(IdleActivityFailure? failure) {
    // A later acquisition cannot establish release of an older token.
    if (_activityChanges.isClosed ||
        _activityFailure == IdleActivityFailure.release ||
        failure == _activityFailure)
      return;
    _activityFailure = failure;
    _activityChanges.add(null);
  }

  _PlaybackObservations? _observations;
  void close() {
    _observations?.close();
    unawaited(_activityChanges.close());
    playback.dispose();
    player.dispose();
    vault.close();
    network.close();
    database.close();
  }
}

typedef FocusedPlayback = void Function() Function(
  void Function(IdleActivityFailure?) report,
);

/// One picture callback serves the shared engine, across live, movie and
/// episode playback. Format observations still belong only to live channels.
final class _PlaybackObservations {
  _PlaybackObservations(
    this.session,
    this.diagnostics,
    this.beginFocusedPlayback,
  ) {
    diagnostics.onFirstFrame = (generation) {
      if (generation != _generation) return;
      _confirmed = true;
      _activity();
      _record();
    };
    _player = session.player.events.listen((event) {
      if (event case PhaseChanged(phase: PlaybackPhase.opening)) {
        _generation = event.generation;
        _saved = null;
        _confirmed = false;
        _playing = false;
      } else if (event.generation == _generation) {
        if (event is PlaybackFailed ||
            event is PhaseChanged &&
                (event.phase == PlaybackPhase.stopped ||
                    event.phase == PlaybackPhase.ended)) {
          _generation = null;
          _playing = false;
        } else if (event is PhaseChanged) {
          _playing = event.phase == PlaybackPhase.playing;
        } else {
          return;
        }
      } else {
        return;
      }
      _activity();
    }, onDone: close);
    _live = session.playback.states.listen((state) {
      if (state == LiveStatus.playing) _record();
    });
  }
  final GuidecastSession session;
  final MpvDiagnostics diagnostics;
  final FocusedPlayback? beginFocusedPlayback;
  void Function()? _endActivity;
  bool _playing = false;

  // Neither playing alone (including audio) nor a picture on pause is
  // sufficient. The first fresh picture and playing may arrive in either order.
  void _activity() {
    if (_generation != null && _confirmed && _playing) {
      _endActivity ??= beginFocusedPlayback?.call(session._reportActivity);
    } else {
      _endActivity?.call();
      _endActivity = null;
    }
  }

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
    _activity();
    unawaited(_player.cancel());
    unawaited(_live.cancel());
  }
}
