import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:vault_core/vault_core.dart';

/// Keep numeric identifiers and driver event tokens inside the adapter.
final class _TrackBinding {
  _TrackBinding(this.event, this.allowed, this.active) {
    final caps = event.capabilities;
    void add(
      List<int> ids,
      int? active,
      Map<int, TrackLanguage> labels,
      bool subtitle,
    ) {
      final name = subtitle ? 'Subtitle' : 'Audio';
      for (final (index, id) in ids.indexed) {
        final language = labels[id]?.label;
        final choice = PlaybackTrack(
          ['$name ${index + 1}', if (language != null) language].join(' · '),
          subtitle: subtitle,
          selected: id == active,
        );
        _ids[choice] = id;
      }
    }

    add(caps.audio, event.audio, event.audioLanguages, false);
    if (caps.subtitles.isNotEmpty) {
      _ids[PlaybackTrack(
            'Subtitles off',
            subtitle: true,
            selected: event.subtitle == null,
          )] =
          null;
      add(caps.subtitles, event.subtitle, event.subtitleLanguages, true);
    }
  }
  final TracksChanged event;
  final bool Function() allowed, active;
  final _ids = Map<PlaybackTrack, int?>.identity();
  late final List<PlaybackTrack> choices = List.unmodifiable(_ids.keys);

  TrackResult send(PlayerEngine engine, PlaybackTrack choice) {
    if (!_ids.containsKey(choice)) return TrackResult.stale;
    if (!active()) return TrackResult.inactive;
    if (!allowed()) return TrackResult.denied;
    try {
      engine.select(
        choice.subtitle ? TrackKind.subtitle : TrackKind.audio,
        _ids[choice],
        expected: event,
      );
      return TrackResult.accepted;
    } on PlayerFailure catch (failure) {
      return switch (failure) {
        PlayerFailure.cancelled => TrackResult.cancelled,
        PlayerFailure.closed => TrackResult.closed,
        PlayerFailure.unavailable => TrackResult.unavailable,
        PlayerFailure.unsupported => TrackResult.unsupported,
        PlayerFailure.refused => TrackResult.refused,
        PlayerFailure.redirectBlocked => TrackResult.redirectBlocked,
        PlayerFailure.providerLimit => TrackResult.providerLimit,
        PlayerFailure.serverRejected => TrackResult.serverRejected,
        PlayerFailure.authentication => TrackResult.authentication,
        PlayerFailure.transport => TrackResult.transport,
        PlayerFailure.decode => TrackResult.decode,
        PlayerFailure.source => TrackResult.source,
      };
    } catch (_) {
      return TrackResult.unknown;
    }
  }
}

/// One app-scoped session. Subscription lifetime and generation both have to
/// match before a driver event is allowed to update the viewer.
final class XtreamOnDemandSession implements OnDemandSession {
  XtreamOnDemandSession(this._engine, this._db, this._vault, this._policy);
  final PlayerEngine _engine;
  final LocalDatabase _db;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  StreamSubscription<DatabaseChange>? _library;
  StreamSubscription<PlayerEvent>? _events;
  StreamController<OnDemandProgress>? _output;
  _TrackBinding? _tracks;
  @override
  TrackResult selectTrack(PlaybackTrack choice) =>
      _tracks?.send(_engine, choice) ?? TrackResult.stale;

  @override
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed) {
    stop();
    final out = _output = StreamController<OnDemandProgress>();
    bool permitted() {
      try {
        if (out.isClosed || !allowed() || !item.supported) return false;
        final episode = item.episode;
        if (episode == null)
          return _db.visibleMovie(item.providerId, item.title);
        final saved = _db.seriesDetails(item.providerId, item.title);
        return saved != null &&
            saved.rows.any(
              (row) =>
                  row.id == episode.id &&
                  row.title == episode.title &&
                  row.season == episode.season &&
                  row.number == episode.number &&
                  row.format == item.format,
            );
      } catch (_) {
        return false;
      }
    }

    int? generation;
    var seek = false;
    PlaybackInformation? information;
    var position = Duration.zero;
    var phase = OnDemandPhase.loading;
    void report(OnDemandPhase next) {
      if (out.isClosed) return;
      phase = next;
      final active =
          phase == OnDemandPhase.playing || phase == OnDemandPhase.paused;
      out.add((
        phase: phase,
        position: position,
        seek: seek,
        information: active ? information : null,
      ));
      if (phase.terminal) _release();
    }

    void failure(Object reason) {
      if (!permitted()) return report(OnDemandPhase.denied);
      report(switch (reason) {
        PlayerFailure.authentication => OnDemandPhase.rejected,
        PlayerFailure.refused ||
        PlayerFailure.redirectBlocked => OnDemandPhase.redirectBlocked,
        PlayerFailure.providerLimit ||
        PlayerFailure.serverRejected => OnDemandPhase.refused,
        PlayerFailure.unsupported => OnDemandPhase.unsupported,
        PlayerFailure.cancelled => OnDemandPhase.cancelled,
        _ => OnDemandPhase.failed,
      });
    }

    _library = _db.changes.listen((_) {
      if (!permitted()) report(OnDemandPhase.denied);
    });
    _events = _engine.events.listen((event) {
      if (out.isClosed || event.generation != generation) return;
      switch (event) {
        case PlaybackFailed(failure: final reason):
          failure(reason);
        case PhaseChanged(:final phase):
          report(switch (phase) {
            PlaybackPhase.playing => OnDemandPhase.playing,
            PlaybackPhase.paused => OnDemandPhase.paused,
            PlaybackPhase.buffering => OnDemandPhase.buffering,
            PlaybackPhase.opening => OnDemandPhase.loading,
            PlaybackPhase.ended => OnDemandPhase.ended,
            PlaybackPhase.stopped => OnDemandPhase.cancelled,
          });
        case PositionChanged(position: final current):
          position = current;
          report(phase);
        case VideoChanged(:final video):
          information = PlaybackInformation(
            event.generation,
            item.identity,
            tracks: _tracks?.choices,
            codec: video.codec?.label,
            width: video.width,
            height: video.height,
            fps: video.fps,
          );
          report(phase);
        case TracksChanged(:final capabilities):
          final tracks = _tracks = _TrackBinding(
            event,
            permitted,
            () =>
                phase == OnDemandPhase.playing || phase == OnDemandPhase.paused,
          );
          information = information?.withTracks(tracks.choices);
          seek = capabilities.seek;
          report(phase);
      }
    });
    Future<void> open() async {
      try {
        final ext = item.format?.trim().toLowerCase();
        if (ext != 'mp4' && ext != 'mkv') {
          return report(OnDemandPhase.unsupported);
        }
        if (!permitted()) return report(OnDemandPhase.denied);
        await _engine.open(MediaKind.onDemand, (tune) async {
          generation = tune.generation;
          information = PlaybackInformation(tune.generation, item.identity);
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
              item.episode == null ? 'movie' : 'series',
              ...parts,
              '${item.streamId}.$ext',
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
      phase: OnDemandPhase.cancelled,
      position: Duration.zero,
      seek: false,
      information: null,
    ));
    _release();
  }

  void _release() {
    if (_output == null) return;
    _tracks = null;
    _output?.close();
    _output = null;
    _library?.cancel();
    _events?.cancel();
    _engine.stop();
  }
}

/// Borrows the host's one engine. Never save an address between attempts.
final class XtreamLive implements LiveTransport {
  XtreamLive(
    this._engine,
    this._vault,
    this._policy,
    this._database, {
    this.interactive = false,
  });
  final bool interactive;
  LiveIncompatibility? _incompatibility;
  @override
  LiveIncompatibility? get incompatibility => _incompatibility;

  PlaybackInformation? _information;
  @override
  PlaybackInformation? get information => _information;
  final LocalDatabase _database;
  final PlayerEngine _engine;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  StreamSubscription<PlayerEvent>? _subscription;
  StreamSubscription<DatabaseChange>? _membership;
  StreamController<LiveEvent>? _events;
  _TrackBinding? _tracks;
  @override
  TrackResult selectTrack(PlaybackTrack choice) =>
      _tracks?.send(_engine, choice) ?? TrackResult.stale;

  @override
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format) {
    stop();
    final events = _events = StreamController<LiveEvent>();
    int? generation;
    var playing = false, started = false;
    Tune? opening;
    void failed(Object error, UnsupportedMedia? detail) {
      if (events.isClosed) return;
      final event = _failure(error);
      _incompatibility = event == LiveEvent.incompatible
          ? _incompatible(format, detail, started)
          : null;
      events.add(event);
    }

    final key = LibraryKey(LibraryKind.live, channel.id);
    bool permitted() {
      try {
        return _database.containsListing(key);
      } catch (_) {
        return false;
      }
    }

    // A refresh may move a playing channel into a protected group. Invalidate
    // the engine even while source resolution is waiting for secure storage.
    _membership = _database.changes.listen((change) {
      if (events.isClosed ||
          change == DatabaseChange.favourites ||
          change == DatabaseChange.guide ||
          permitted())
        return;
      events.add(LiveEvent.blocked);
      stop();
    });
    _subscription = _engine.events.listen((event) {
      if (events.isClosed || event.generation != generation) return;
      switch (event) {
        case PlaybackFailed(:final failure, :final unsupported):
          failed(failure, unsupported);
        case TracksChanged():
          final tracks = _tracks = _TrackBinding(
            event,
            permitted,
            () => playing && !events.isClosed,
          );
          _information = _information?.withTracks(tracks.choices);
          if (playing && _information != null) events.add(LiveEvent.playing);
        case PhaseChanged(phase: PlaybackPhase.playing):
          started = true;
          playing = true;
          events.add(LiveEvent.playing);
        case VideoChanged(:final video):
          final label = channel.label;
          if (label != null) {
            _information = PlaybackInformation(
              event.generation,
              label,
              tracks: _tracks?.choices,
              codec: video.codec?.label,
              width: video.width,
              height: video.height,
              fps: video.fps,
            );
            if (playing) events.add(LiveEvent.playing);
          }
        case PhaseChanged(phase: PlaybackPhase.buffering):
          playing = false;
          events.add(LiveEvent.buffering);
        case PhaseChanged(phase: PlaybackPhase.ended):
          events.add(LiveEvent.interrupted);
        default:
          break;
      }
    });
    Future<void> open() async {
      try {
        generation = await _engine.open(MediaKind.live, (tune) async {
          opening = tune;
          final credentials = await _vault.read(VaultKey.login);
          generation = tune.generation;
          if (!tune.active || events.isClosed) throw PlayerFailure.cancelled;
          // A refresh can remove the channel while the vault or retry timer
          // is pending. Check the current library on every resolution.
          if (!permitted()) {
            throw PlayerFailure.refused;
          }
          final base = Uri.parse(credentials.server);
          if (!_policy.allows(base) ||
              base.hasQuery ||
              [
                credentials.username,
                credentials.password,
              ].any((part) => part.isEmpty || part == '.' || part == '..')) {
            throw PlayerFailure.refused;
          }
          if (channel.label case final label?) {
            _information = PlaybackInformation(tune.generation, label);
          }
          final hls = format == LiveFormat.hls;
          final uri = base.replace(
            pathSegments: [
              ...base.pathSegments.where((segment) => segment.isNotEmpty),
              'live',
              credentials.username,
              credentials.password,
              '${channel.id}.${hls ? 'm3u8' : 'ts'}',
            ],
          );
          if (!_policy.allowsForwarding(base, uri)) throw PlayerFailure.refused;
          return MediaSource(
            uri,
            hls ? StreamFormat.hls : StreamFormat.transportStream,
            permitsHandoff: !interactive
                ? null
                : (target) {
                    final destination = target.toString().toLowerCase();
                    return tune.active &&
                        !events.isClosed &&
                        permitted() &&
                        !target.hasQuery &&
                        !destination.contains('%') &&
                        ![credentials.username, credentials.password].any(
                          (part) => destination.contains(part.toLowerCase()),
                        );
                  },
          );
        });
        if (!events.isClosed) events.add(LiveEvent.playing);
      } catch (error) {
        failed(error, opening?.unsupported);
      }
    }

    unawaited(open());
    return events.stream;
  }

  LiveIncompatibility _incompatible(
    LiveFormat format,
    UnsupportedMedia? detail,
    bool started,
  ) {
    final expected = format == LiveFormat.hls
        ? StreamFormat.hls
        : StreamFormat.transportStream;
    if (detail == null || detail.format != expected) {
      return LiveIncompatibility(
        format,
        started ? LiveOperation.player : LiveOperation.open,
        LiveCause.unknown,
      );
    }
    final operation = switch (detail.operation) {
      UnsupportedOperation.open => LiveOperation.open,
      UnsupportedOperation.refresh => LiveOperation.refresh,
      UnsupportedOperation.player => LiveOperation.player,
    };
    final cause = switch (detail.cause) {
      UnsupportedCause.missing => LiveCause.missing,
      UnsupportedCause.mediaType => LiveCause.mediaType,
      UnsupportedCause.masterPlaylist => LiveCause.masterPlaylist,
      UnsupportedCause.oversized => LiveCause.oversized,
      UnsupportedCause.invalidEncoding => LiveCause.invalidEncoding,
      UnsupportedCause.invalidHeader => LiveCause.invalidHeader,
      UnsupportedCause.invalidSequence => LiveCause.invalidSequence,
      UnsupportedCause.invalidTargetDuration => LiveCause.invalidTargetDuration,
      UnsupportedCause.targetLimit => LiveCause.targetLimit,
      UnsupportedCause.missingDuration => LiveCause.missingDuration,
      UnsupportedCause.missingSegment => LiveCause.missingSegment,
      UnsupportedCause.afterEnd => LiveCause.afterEnd,
      UnsupportedCause.empty => LiveCause.empty,
      UnsupportedCause.alternateRendition => LiveCause.alternateRendition,
      UnsupportedCause.key => LiveCause.key,
      UnsupportedCause.byteRange => LiveCause.byteRange,
      UnsupportedCause.discontinuity => LiveCause.discontinuity,
      UnsupportedCause.initMap => LiveCause.initMap,
      UnsupportedCause.unknownFeature => LiveCause.unknownFeature,
      UnsupportedCause.trackLimit => LiveCause.trackLimit,
      UnsupportedCause.frameLimit => LiveCause.frameLimit,
    };
    return LiveIncompatibility(format, operation, cause);
  }

  LiveEvent _failure(Object error) => switch (error) {
    PlayerFailure.authentication => LiveEvent.rejected,
    PlayerFailure.redirectBlocked => LiveEvent.redirectBlocked,
    PlayerFailure.providerLimit => LiveEvent.providerLimit,
    PlayerFailure.refused => LiveEvent.blocked,
    PlayerFailure.unsupported || PlayerFailure.decode => LiveEvent.incompatible,
    PlayerFailure.transport => LiveEvent.interrupted,
    _ => LiveEvent.failed,
  };

  @override
  void stop() {
    _tracks = null;
    _information = null;
    _incompatibility = null;
    unawaited(_membership?.cancel());
    _membership = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_events?.close());
    _events = null;
    _engine.stop();
  }
}
