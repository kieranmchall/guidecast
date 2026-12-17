import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:vault_core/vault_core.dart';

/// One app-scoped session. Subscription lifetime and generation both have to
/// match before a driver event is allowed to update the viewer.
final class XtreamMovieSession implements MovieSession {
  XtreamMovieSession(this._engine, this._db, this._vault, this._policy);
  final PlayerEngine _engine;
  final LocalDatabase _db;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  StreamSubscription<DatabaseChange>? _library;
  StreamSubscription<PlayerEvent>? _events;
  StreamController<MovieProgress>? _output;

  @override
  Stream<MovieProgress> play(MovieTarget item, bool Function() allowed) {
    stop();
    final out = _output = StreamController<MovieProgress>();
    bool permitted() {
      try {
        return !out.isClosed &&
            allowed() &&
            item.supported &&
            _db.visibleMovie(item.providerId, item.title);
      } catch (_) {
        return false;
      }
    }

    int? generation;
    var seek = false;
    var position = Duration.zero;
    var phase = MoviePhase.loading;
    void report(MoviePhase next) {
      if (out.isClosed) return;
      phase = next;
      out.add((phase: phase, position: position, seek: seek));
      if (phase == MoviePhase.ended ||
          phase == MoviePhase.failed ||
          phase == MoviePhase.denied) {
        _release();
      }
    }

    void failure(Object reason) {
      report(
        reason == PlayerFailure.authentication ||
                reason == PlayerFailure.refused ||
                reason == PlayerFailure.cancelled
            ? MoviePhase.denied
            : MoviePhase.failed,
      );
    }

    _library = _db.changes.listen((_) {
      if (!permitted()) report(MoviePhase.denied);
    });
    _events = _engine.events.listen((event) {
      if (out.isClosed || event.generation != generation) return;
      switch (event) {
        case PlaybackFailed(failure: final reason):
          failure(reason);
        case PhaseChanged(:final phase):
          report(switch (phase) {
            PlaybackPhase.playing => MoviePhase.playing,
            PlaybackPhase.paused => MoviePhase.paused,
            PlaybackPhase.buffering => MoviePhase.buffering,
            PlaybackPhase.opening => MoviePhase.loading,
            PlaybackPhase.ended || PlaybackPhase.stopped => MoviePhase.ended,
          });
        case PositionChanged(position: final current):
          position = current;
          report(phase);
        case TracksChanged(:final capabilities):
          seek = capabilities.seek;
          report(phase);
      }
    });
    Future<void> open() async {
      try {
        final ext = item.format?.trim().toLowerCase();
        if (!permitted() ||
            !RegExp(r'^[1-9][0-9]*$').hasMatch(item.providerId) ||
            (ext != 'mp4' && ext != 'mkv'))
          throw PlayerFailure.refused;
        await _engine.open(MediaKind.onDemand, (tune) async {
          generation = tune.generation;
          final login = await _vault.read(VaultKey.login);
          if (!tune.active || !permitted()) throw PlayerFailure.refused;
          final base = Uri.parse(login.server);
          final parts = [login.username, login.password];
          if (!_policy.allows(base) ||
              base.hasQuery ||
              parts.any(
                (part) =>
                    part.isEmpty ||
                    part == '.' ||
                    part == '..' ||
                    part.contains(RegExp(r'[/\\\x00-\x1f]')),
              ))
            throw PlayerFailure.refused;
          final uri = base.replace(
            pathSegments: [
              ...base.pathSegments.where((s) => s.isNotEmpty),
              'movie',
              ...parts,
              '${item.providerId}.$ext',
            ],
          );
          if (!_policy.allowsForwarding(base, uri)) throw PlayerFailure.refused;
          return MediaSource(
            uri,
            ext == 'mkv' ? StreamFormat.mkv : StreamFormat.mp4,
            permitsHandoff: (target) {
              final destination = target.toString().toLowerCase();
              return tune.active &&
                  permitted() &&
                  !destination.contains('%') &&
                  !parts.any(
                    (part) => destination.contains(part.toLowerCase()),
                  );
            },
          );
        });
      } catch (error) {
        failure(error);
      }
    }

    unawaited(open());
    return out.stream;
  }

  @override
  void pause(bool value) => _engine.pause(value);
  @override
  void seek(Duration position) => _engine.seek(position);
  @override
  void stop() {
    _output?.add((
      phase: MoviePhase.denied,
      position: Duration.zero,
      seek: false,
    ));
    _release();
  }

  void _release() {
    if (_output == null) return;
    _output?.close();
    _output = null;
    _library?.cancel();
    _events?.cancel();
    _engine.stop();
  }
}
