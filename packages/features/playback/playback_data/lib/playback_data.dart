import 'dart:async';

import 'package:crypto/crypto.dart';
import 'package:database_core/database_core.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:player_core/player_core.dart';
import 'package:vault_core/vault_core.dart';

import 'src/subtitle_privacy.dart';

part 'src/subtitle_directory.dart';
part 'src/subtitle_archive.dart';
part 'src/subtitle_offsets.dart';
part 'src/prepared_subtitles.dart';
part 'src/saved_subtitles.dart';
part 'resume_tracks.dart';
part 'stream_problem.dart';

/// Keep numeric identifiers and driver event tokens inside the adapter.
final class _TrackBinding {
  _TrackBinding(
    this.event,
    this.allowed,
    this.active, {
    bool timing = false,
    this.exactSubtitles = false,
    this.restoreReply = false,
  }) {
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
          canTime: timing && subtitle && id == active,
        );
        _ids[choice] = id;
      }
    }

    add(caps.audio, event.audio, event.audioLanguages, false);
    if (exactSubtitles || caps.subtitles.isNotEmpty) {
      _ids[PlaybackTrack(
            'Subtitles off',
            subtitle: true,
            selected: event.subtitleKnown && event.subtitle == null,
          )] =
          null;
      add(caps.subtitles, event.subtitle, event.subtitleLanguages, true);
    }
  }
  final TracksChanged event;
  final bool exactSubtitles, restoreReply;
  TrackResult? get manualProblem => restoreReply ? null : problem;
  TrackResult? get pauseProblem => switch (event.deferredPauseFailure) {
    DeferredPauseFailure.pause => TrackResult.pauseRejected,
    DeferredPauseFailure.resume => TrackResult.resumeRejected,
    null => null,
  };
  TrackResult? get problem => _switchProblem(event.subtitleSwitchFailure);
  TrackResult? _switchProblem(SubtitleSwitchFailure? failure) =>
      switch (failure) {
        SubtitleSwitchFailure.submission => TrackResult.subtitleSubmission,
        SubtitleSwitchFailure.rejected => TrackResult.subtitleRejected,
        SubtitleSwitchFailure.unconfirmed => TrackResult.subtitleUnconfirmed,
        null => null,
      };
  final bool Function() allowed, active;
  final _ids = Map<PlaybackTrack, int?>.identity();
  late final List<PlaybackTrack> choices = List.unmodifiable(_ids.keys);
  late final _resumeKeysByChoice = _resumeKeys(this);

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
    } on SubtitleSwitchFailure catch (error) {
      return _switchProblem(error)!;
    } on SubtitleTimingFailure {
      return TrackResult.timing;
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
        PlayerFailure.videoRegistry => TrackResult.videoRegistry,
        PlayerFailure.videoContext => TrackResult.videoContext,
        PlayerFailure.videoTexture => TrackResult.videoTexture,
        PlayerFailure.videoRenderer => TrackResult.videoRenderer,
        PlayerFailure.videoSurface => TrackResult.videoSurface,
        PlayerFailure.videoDraw => TrackResult.videoDraw,
        PlayerFailure.videoConversion => TrackResult.videoConversion,
        PlayerFailure.videoOutput => TrackResult.videoOutput,
        PlayerFailure.subtitleOff => TrackResult.subtitleOff,
        PlayerFailure.subtitleOffUnconfirmed =>
          TrackResult.subtitleOffUnconfirmed,
        PlayerFailure.subtitleTimeout => TrackResult.subtitleTimeout,
      };
    } catch (_) {
      return TrackResult.unknown;
    }
  }
}

// Live retries use the same channel instance. The player retains only a fresh
// opaque token and cannot recover the selection, address or credentials.
final _outputKeys = Expando<Object>();
Object _outputKey(Object selection) => _outputKeys[selection] ??= Object();

Stream<void> _accessChanges(LocalDatabase db) => db.changes
    .where(
      (event) =>
          event != DatabaseChange.progress && event != DatabaseChange.guide,
    )
    .map<void>((_) {});

/// One app-scoped session. Subscription lifetime and generation both have to
/// match before a driver event is allowed to update the viewer.
final class XtreamOnDemandSession
    implements
        OnDemandSession,
        SubtitleAdjustment,
        PlaybackAccess,
        SubtitlePlaybackAccess,
        StreamFailureSource {
  StreamProblem? _streamProblem;
  @override
  StreamProblem? get streamProblem => _streamProblem;

  XtreamOnDemandSession(
    this._engine,
    this._db,
    this._vault,
    this._policy, {
    this.beginHistory,
    this.resolveSubtitle,
  });
  final PlaybackHistory Function(OnDemandTarget item)? beginHistory;

  /// Trusted synchronous lookup in a prepared, private local cache by digest.
  /// Never perform I/O here. Choice storage is enabled by this resolver or
  /// a [SessionSubtitleDirectory] that explicitly allows download reuse.
  final List<int>? Function(String digest)? resolveSubtitle;
  SessionSubtitleDirectory? _replay;
  VaultAccount? _libraryScope;
  _SavedSubtitles? _saved;
  PlaybackHistory? _history;
  _Corrections? _corrections;
  Tune? _tune;
  Duration? _manualTarget;
  Timer? _manualDeadline;
  Timer? _resumeDeadline;
  static const _resumeTimeout = Duration(seconds: 10);
  static const _seekTolerance = Duration(seconds: 5);
  static const _manualTimeout = Duration(seconds: 2);
  final PlayerEngine _engine;
  final LocalDatabase _db;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  @override
  Stream<void> get accessChanges => _accessChanges(_db);
  @override
  bool canSearchSubtitles(int generation) {
    final tune = _tune;
    return tune != null &&
        tune.active &&
        tune.generation == generation &&
        _canControl?.call() == true;
  }

  bool Function()? _canControl;
  StreamSubscription<DatabaseChange>? _library;
  StreamSubscription<PlayerEvent>? _events;
  StreamController<OnDemandProgress>? _output;
  _TrackBinding? _tracks;
  _ResumeSelections? _selections;

  @override
  TrackResult selectTrack(PlaybackTrack choice) {
    final binding = _tracks;
    if (binding == null) return TrackResult.stale;
    final result = binding.send(_engine, choice);
    if (result == TrackResult.accepted && identical(binding, _tracks)) {
      _selections?.requested(binding, choice);
      if (!choice.subtitle) return result;
      final id = binding._ids[choice];
      _saved?.selected(
        binding,
        id: id,
        digest: binding.event.attachedSubtitles[id],
      );
    }
    return result;
  }

  @override
  TimingResult timing(PlaybackTrack track, Duration? value) {
    TimingResult failed(TimingProblem cause) => (offset: null, problem: cause);
    final binding = _tracks;
    final player = _engine;
    if (binding == null ||
        !binding._ids.containsKey(track) ||
        !track.canTime ||
        player is! SubtitleTiming) {
      return failed(TimingProblem.stale);
    }
    if (!binding.active()) return failed(TimingProblem.inactive);
    if (!binding.allowed()) return failed(TimingProblem.denied);
    try {
      final timing = player as SubtitleTiming;
      if (value != null)
        timing.setSubtitleOffset(value, expected: binding.event);
      final applied = timing.subtitleOffset(expected: binding.event);
      if (value != null) {
        if (value != applied) return failed(TimingProblem.rejected);
        _corrections?.save(applied);
      }
      return (offset: applied, problem: _corrections?.problem);
    } on SubtitleTimingFailure catch (error) {
      return failed(switch (error) {
        SubtitleTimingFailure.invalidOffset => TimingProblem.invalid,
        SubtitleTimingFailure.rejected => TimingProblem.rejected,
        SubtitleTimingFailure.restore => TimingProblem.restore,
      });
    } on PlayerFailure catch (error) {
      return failed(
        error == PlayerFailure.cancelled
            ? TimingProblem.stale
            : TimingProblem.inactive,
      );
    } catch (_) {
      return failed(TimingProblem.unknown);
    }
  }

  @override
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed) {
    stop();
    final out = _output = StreamController<OnDemandProgress>();
    final corrections = _corrections = _Corrections(_db, item);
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
    Duration? resume;
    var playing = false, resumeSent = false;
    PlaybackInformation? information;
    var position = Duration.zero;
    Duration? total;
    var phase = OnDemandPhase.loading;
    final resolver = resolveSubtitle;
    late final _SavedSubtitles? saved;
    void report(OnDemandPhase next, [ResumeFailure? problem]) {
      if (out.isClosed) return;
      phase = next;
      if (next == OnDemandPhase.denied) {
        _replay?._forget();
        if (out.isClosed || !identical(out, _output)) return;
      }
      final active =
          phase == OnDemandPhase.playing || phase == OnDemandPhase.paused;
      if (active && resume != null) return;
      final binding = _tracks;
      if (active && binding != null) {
        if (saved != null && !saved._attempted) {
          unawaited(saved.restore(this, binding));
          if (out.isClosed) return;
        }
        // An automatic audio change can invalidate the exact snapshot that
        // a file lookup needs. Let that lookup and its command settle first.
        if (saved?.restoring != true) _selections?.update(_engine, binding);
        if (out.isClosed) return;
        final failures = _selections?.failures;
        if (information?.savedSubtitleProblem != saved?.problem ||
            information?.restoreFailures != failures) {
          information = information?.withTracks(
            binding.choices,
            savedSubtitleProblem: saved?.problem,
            trackProblem: binding.manualProblem,
            pauseProblem: binding.pauseProblem,
            restoreFailures: failures,
          );
        }
      }
      out.add((
        phase: phase,
        resumeFailure: problem,
        position: position,
        duration: total,
        seek: seek,
        information: active ? information : null,
      ));
      if (phase.terminal) _release(ended: phase == OnDemandPhase.ended);
    }

    saved = _saved = resolver == null && _replay == null
        ? null
        : _SavedSubtitles(_db, item, resolver, _replay, () => report(phase));

    void resumeFailed(ResumeFailure problem) {
      if (!permitted()) return report(OnDemandPhase.denied);
      report(OnDemandPhase.failed, problem);
    }

    void failure(
      Object reason, [
      SeekFailure? seekFailure,
      InputProblem? detail,
    ]) {
      if (!permitted()) return report(OnDemandPhase.denied);
      _streamProblem = _problem(detail, resuming: resumeSent && resume != null);
      // Drivers can report a decode error while the seek is pending.
      // That alone does not establish rejection of the seek command.
      if (resumeSent && resume != null && reason == PlayerFailure.decode) {
        return resumeFailed(
          ResumeFailure(
            seekFailure == SeekFailure.rejected
                ? ResumeStep.rejected
                : ResumeStep.interrupted,
          ),
        );
      }
      report(switch (reason) {
        PlayerFailure.videoRegistry => OnDemandPhase.videoRegistry,
        PlayerFailure.videoContext => OnDemandPhase.videoContext,
        PlayerFailure.videoTexture => OnDemandPhase.videoTexture,
        PlayerFailure.videoRenderer => OnDemandPhase.videoRenderer,
        PlayerFailure.videoSurface => OnDemandPhase.videoSurface,
        PlayerFailure.videoDraw => OnDemandPhase.videoDraw,
        PlayerFailure.videoConversion => OnDemandPhase.videoConversion,
        PlayerFailure.videoOutput => OnDemandPhase.videoOutput,
        PlayerFailure.subtitleOff => OnDemandPhase.subtitleOff,
        PlayerFailure.subtitleOffUnconfirmed =>
          OnDemandPhase.subtitleOffUnconfirmed,
        PlayerFailure.subtitleTimeout => OnDemandPhase.subtitleTimeout,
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

    void resumeIfReady() {
      final target = resume;
      if (!playing || target == null || resumeSent || _tune?.active != true)
        return;
      if (!permitted()) return report(OnDemandPhase.denied);
      _resumeDeadline ??= Timer(
        _resumeTimeout,
        () => resumeFailed(
          ResumeFailure(
            resumeSent ? ResumeStep.timeout : ResumeStep.unavailable,
          ),
        ),
      );
      // Some containers expose seeking only after the first playback event.
      if (!seek) return;
      try {
        _engine.seek(target);
        resumeSent = true;
      } on PlayerFailure catch (reason) {
        if (reason == PlayerFailure.unsupported) {
          return resumeFailed(const ResumeFailure(ResumeStep.rejected));
        }
        if (reason == PlayerFailure.unavailable ||
            reason == PlayerFailure.closed) {
          return resumeFailed(const ResumeFailure(ResumeStep.unavailable));
        }
        failure(reason);
      } catch (_) {
        resumeFailed(const ResumeFailure(ResumeStep.unknown));
      }
    }

    _canControl = () {
      if (permitted()) return true;
      report(OnDemandPhase.denied);
      return false;
    };
    _library = _db.changes.listen((change) {
      if (change != DatabaseChange.progress) _canControl?.call();
    });
    _events = _engine.events.listen((event) {
      if (out.isClosed || event.generation != generation) return;
      switch (event) {
        case PlaybackFailed(failure: final reason, :final seekFailure):
          failure(reason, seekFailure, event.inputProblem);
        case PhaseChanged(phase: final playerPhase):
          if (playerPhase == PlaybackPhase.playing) {
            playing = true;
            resumeIfReady();
          }
          if (out.isClosed) return;
          if (playerPhase == PlaybackPhase.ended && resume != null) {
            resumeFailed(const ResumeFailure(ResumeStep.ended));
            return;
          }
          if (playerPhase == PlaybackPhase.paused) _history?.flush();
          phase = switch (playerPhase) {
            PlaybackPhase.playing => OnDemandPhase.playing,
            PlaybackPhase.paused => OnDemandPhase.paused,
            PlaybackPhase.buffering => OnDemandPhase.buffering,
            PlaybackPhase.opening => OnDemandPhase.loading,
            PlaybackPhase.ended => OnDemandPhase.ended,
            PlaybackPhase.stopped => OnDemandPhase.cancelled,
          };
          report(phase);
        case PositionChanged(position: final current, :final duration):
          final saved = resume;
          if (saved != null) {
            // A queued pre-seek tick near the beginning may be within the
            // tolerance but must never move a short checkpoint backwards.
            if (!resumeSent ||
                current < saved ||
                current - saved > _seekTolerance)
              return;
            resume = null;
            _resumeDeadline?.cancel();
            _resumeDeadline = null;
          }
          // A manual seek may be imprecise or rejected asynchronously. Keep
          // reporting real samples even while awaiting the requested jump.
          final target = _manualTarget;
          final reached =
              target != null && (current - target).abs() <= _seekTolerance;
          if (reached) _clearManualSeek();
          position = current;
          total = duration;
          if (playing) {
            _history?.observe(current, duration);
            if (reached || saved != null || phase == OnDemandPhase.paused)
              _history?.flush();
          }
          report(phase);
        case VideoChanged(:final video):
          information = PlaybackInformation(
            event.generation,
            item.identity,
            tracks: _tracks?.choices,
            trackProblem: _tracks?.manualProblem,
            pauseProblem: _tracks?.pauseProblem,
            codec: video.codec?.label,
            width: video.width,
            height: video.height,
            fps: video.fps,
          );
          report(phase);
        case TracksChanged(:final capabilities):
          if (_engine case SubtitleTiming timing) {
            if (!permitted()) return report(OnDemandPhase.denied);
            corrections.observe(event, timing);
          }
          saved?.observe(event, permitted);
          // Either archive callback may have stopped or replaced this tune.
          if (out.isClosed || !identical(out, _output)) return;
          final tracks = _tracks = _TrackBinding(
            event,
            permitted,
            () =>
                phase == OnDemandPhase.playing || phase == OnDemandPhase.paused,
            timing: _engine is SubtitleTiming,
            exactSubtitles: saved != null && event.videoFingerprint != null,
            restoreReply: _selections?.awaitingSubtitle == true,
          );
          information = information?.withTracks(
            tracks.choices,
            trackProblem: tracks.manualProblem,
            pauseProblem: tracks.pauseProblem,
          );
          seek = capabilities.seek;
          resumeIfReady();
          if (!out.isClosed) _selections?.observe(tracks);
          if (!out.isClosed) report(phase);
      }
    });
    Future<void> open() async {
      try {
        final ext = item.format?.trim().toLowerCase();
        if (ext != 'mp4' && ext != 'mkv') {
          return report(OnDemandPhase.unsupported);
        }
        if (!permitted()) return report(OnDemandPhase.denied);
        try {
          _history = beginHistory?.call(item);
        } on ResumeFailure catch (problem) {
          return resumeFailed(problem);
        } catch (_) {
          return resumeFailed(
            ResumeFailure(item.restart ? ResumeStep.restart : ResumeStep.open),
          );
        }
        resume = _history?.resume;
        if (_history case final history?)
          _selections = _ResumeSelections(history, () => report(phase));
        await _engine.open(MediaKind.onDemand, (tune) async {
          if (out.isClosed || !tune.active) throw PlayerFailure.cancelled;
          _tune = tune;
          generation = tune.generation;
          information = PlaybackInformation(tune.generation, item.identity);
          final login = await _vault.read(VaultKey.login);
          if (!tune.active || !permitted()) throw PlayerFailure.refused;
          _libraryScope = login.library;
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
            outputRetryKey: item.selectionToken,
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
        failure(error, null, _tune?.inputProblem);
      }
    }

    unawaited(open());
    return out.stream;
  }

  @override
  void pause(bool value) {
    if (_tune?.active == true && _canControl?.call() == true)
      _engine.pause(value);
  }

  @override
  void seek(Duration position) {
    final tune = _tune;
    if (tune == null || !tune.active || _resumeDeadline != null) return;
    if (_canControl?.call() != true) return;
    _engine.seek(position);
    final history = _history;
    if (history == null) return;
    _clearManualSeek();
    _manualTarget = position;
    _manualDeadline = Timer(_manualTimeout, () {
      _clearManualSeek();
      if (tune.active) history.flush();
    });
  }

  void _clearManualSeek() {
    _manualDeadline?.cancel();
    _manualDeadline = null;
    _manualTarget = null;
  }

  @override
  void stop() {
    _streamProblem = null;
    _output?.add((
      phase: OnDemandPhase.cancelled,
      resumeFailure: null,
      position: Duration.zero,
      duration: null,
      seek: false,
      information: null,
    ));
    _release();
  }

  void _release({bool ended = false}) {
    if (_output == null) return;
    _resumeDeadline?.cancel();
    _resumeDeadline = null;
    _history?.finish(ended);
    _history = null;
    _corrections = null;
    _saved?.revokeDownload();
    _saved = null;
    _selections = null;
    _clearManualSeek();
    _tracks = null;
    _output?.close();
    _output = null;
    _canControl = null;
    _library?.cancel();
    _events?.cancel();
    // A queued stop can arrive after a different session has already taken
    // ownership of the shared engine. Only stop our own active tune.
    final tune = _tune;
    _tune = null;
    if (tune?.active == true) _engine.stop();
  }
}

/// Borrows the host's one engine. Never save an address between attempts.
final class XtreamLive
    implements
        LiveTransport,
        VideoFailureSource,
        LiveAccess,
        StreamFailureSource,
        LiveRecoverySource {
  StreamProblem? _streamProblem;
  @override
  StreamProblem? get streamProblem => _streamProblem;
  bool _providerHostChanged = false;
  @override
  bool get providerHostChanged => _providerHostChanged;
  VideoProblem? _videoProblem;
  @override
  VideoProblem? get videoProblem => _videoProblem;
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
  Stream<void> get accessChanges => _accessChanges(_database);

  // A saved channel can be the last visible reference to a hidden group.
  // Only the current running engine may continue after removal. A new
  // source, a retry and history all go through the normal listing check.
  LiveChannel? _active;
  bool _saved = false;

  @override
  LiveAccessFailure? restriction(LiveChannel channel) {
    try {
      final key = LibraryKey(LibraryKind.live, channel.id);
      final current = channel.searchCurrent;
      // Hidden groups are searchable. A route cannot override a lock or
      // substitute a renamed channel, even on a delayed retry.
      final bool allowed;
      if (current != null) {
        allowed =
            current() && _database.search.listing(key)?.title == channel.label;
      } else if (_database.containsListing(key)) {
        if (identical(channel, _active)) _saved = _database.isSaved(key);
        allowed = true;
      } else {
        allowed =
            identical(channel, _active) &&
            _saved &&
            channel.label != null &&
            _database.canAccessListing(key) &&
            _database.search.listing(key)?.title == channel.label;
      }
      return allowed ? null : LiveAccessFailure.unavailable;
    } on DatabaseFailure catch (error) {
      return switch (error) {
        DatabaseFailure.invalid => LiveAccessFailure.invalid,
        DatabaseFailure.busy => LiveAccessFailure.busy,
        DatabaseFailure.closed => LiveAccessFailure.closed,
        DatabaseFailure.finished => LiveAccessFailure.finished,
        DatabaseFailure.storage => LiveAccessFailure.storage,
        DatabaseFailure.migration => LiveAccessFailure.migration,
      };
    } catch (_) {
      return LiveAccessFailure.unknown;
    }
  }

  LiveAccessFailure? _accessFailure;
  @override
  LiveAccessFailure? get accessFailure => _accessFailure;

  @override
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format) =>
      _start(channel, format, liveEdge: false);

  @override
  Stream<LiveEvent> startAtLiveEdge(LiveChannel channel) =>
      _start(channel, LiveFormat.hls, liveEdge: true);

  Stream<LiveEvent> _start(
    LiveChannel channel,
    LiveFormat format, {
    required bool liveEdge,
  }) {
    stop();
    final events = _events = StreamController<LiveEvent>();
    int? generation;
    var playing = false, started = false;
    Tune? opening;
    void failed(Object error, UnsupportedMedia? detail, InputProblem? issue) {
      if (events.isClosed) return;
      _streamProblem = _problem(issue);
      final event = _failure(error);
      _incompatibility = event == LiveEvent.incompatible
          ? _incompatible(format, detail, started)
          : null;
      events.add(event);
    }

    bool permitted() {
      if (events.isClosed) return false;
      final failure = restriction(channel);
      if (failure == null) return true;
      // Do not rely on a later re-read to reproduce a transient failure.
      // Release immediately but retain the cause until the owner receives it.
      _accessFailure = failure;
      events.add(LiveEvent.blocked);
      _release();
      return false;
    }

    // A refresh may move a playing channel into a protected group. Invalidate
    // the engine even while source resolution is waiting for secure storage.
    _membership = _database.changes.listen((change) {
      if (events.isClosed ||
          change == DatabaseChange.progress ||
          (change == DatabaseChange.guide && channel.searchCurrent == null))
        return;
      if (change != DatabaseChange.favourites) _saved = false;
      permitted();
    });
    _subscription = _engine.events.listen((event) {
      if (events.isClosed || event.generation != generation) return;
      switch (event) {
        case PlaybackFailed(
              failure: PlayerFailure.redirectBlocked,
              liveRefresh: LiveRefreshFailure.providerHostChanged,
            )
            when interactive && started && format == LiveFormat.hls:
          _providerHostChanged = true;
          failed(event.failure, event.unsupported, event.inputProblem);
        case PlaybackFailed(:final failure, :final unsupported):
          failed(failure, unsupported, event.inputProblem);
        case TracksChanged():
          final tracks = _tracks = _TrackBinding(
            event,
            permitted,
            () => playing && !events.isClosed,
          );
          _information = _information?.withTracks(tracks.choices);
          if (playing && _information != null) events.add(LiveEvent.playing);
        case PhaseChanged(phase: PlaybackPhase.playing):
          _active = channel;
          if (!permitted()) return;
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
        if (!permitted()) return;
        generation = await _engine.open(MediaKind.live, (tune) async {
          opening = tune;
          final credentials = await _vault.read(VaultKey.login);
          generation = tune.generation;
          if (!tune.active || events.isClosed) throw PlayerFailure.cancelled;
          // A refresh can remove the channel while the vault or retry timer
          // is pending. Check the current library on every resolution.
          if (!permitted()) throw PlayerFailure.cancelled;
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
            outputRetryKey: _outputKey(channel),
            liveEdge: liveEdge,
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
        if (!events.isClosed) {
          _active = channel;
          if (permitted()) events.add(LiveEvent.playing);
        }
      } catch (error) {
        failed(error, opening?.unsupported, opening?.inputProblem);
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
      UnsupportedCause.emptyInput => LiveCause.emptyInput,
      UnsupportedCause.playerError => LiveCause.playerError,
      UnsupportedCause.startupTimeout => LiveCause.startupTimeout,
      UnsupportedCause.earlyEnd => LiveCause.earlyEnd,
    };
    return LiveIncompatibility(format, operation, cause);
  }

  LiveEvent _failure(Object error) {
    _videoProblem = switch (error) {
      PlayerFailure.videoRegistry => VideoProblem.videoRegistry,
      PlayerFailure.videoContext => VideoProblem.videoContext,
      PlayerFailure.videoTexture => VideoProblem.videoTexture,
      PlayerFailure.videoRenderer => VideoProblem.videoRenderer,
      PlayerFailure.videoSurface => VideoProblem.videoSurface,
      PlayerFailure.videoDraw => VideoProblem.videoDraw,
      PlayerFailure.videoConversion => VideoProblem.videoConversion,
      PlayerFailure.videoOutput => VideoProblem.videoOutput,
      _ => null,
    };
    return switch (error) {
      PlayerFailure.authentication => LiveEvent.rejected,
      PlayerFailure.redirectBlocked => LiveEvent.redirectBlocked,
      PlayerFailure.providerLimit => LiveEvent.providerLimit,
      PlayerFailure.refused => LiveEvent.blocked,
      PlayerFailure.unsupported ||
      PlayerFailure.decode => LiveEvent.incompatible,
      PlayerFailure.transport => LiveEvent.interrupted,
      _ => LiveEvent.failed,
    };
  }

  @override
  void stop() {
    _streamProblem = null;
    _providerHostChanged = false;
    _accessFailure = null;
    _release();
  }

  void _release() {
    _active = null;
    _saved = false;
    _tracks = null;
    _videoProblem = null;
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
