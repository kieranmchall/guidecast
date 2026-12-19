import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

part 'src/subtitle_document.dart';

part 'src/unsupported.dart';

enum MediaKind { live, onDemand }

enum StreamFormat { transportStream, hls, mp4, mkv }

enum TrackKind { audio, subtitle }

enum PlayerFailure {
  cancelled,
  closed,
  unavailable,
  unsupported,
  refused,
  redirectBlocked,
  providerLimit,
  serverRejected,
  authentication,
  transport,
  decode,
  videoRegistry,
  videoContext,
  videoTexture,
  videoRenderer,
  videoSurface,
  videoDraw,
  videoConversion,
  videoOutput,
  subtitleOff,
  subtitleOffUnconfirmed,
  subtitleTimeout,
  source,
}

/// Bounded facts about a failed media request. Never carries a URI or headers.
enum InputOperation { open, refresh, segment, range, read }

enum InputStage { connection, headers, response, manifest, stream }

enum InputCause {
  policy,
  tls,
  missingRedirect,
  emptyRedirect,
  invalidRedirect,
  crossOrigin,
  sameOriginPolicy,
  redirectLimit,
  backoff,
  rateLimit,
  denied,
  unavailable,
  server,
  login,
  hostChange,
  portChange,
  schemeChange,
  onward,
  unsafe,
  address,
  segment,
  range,
  representation,
  interrupted,
  missingValidator,
  unsatisfiedRange,
  unknown,
}

typedef InputProblem = ({
  InputOperation operation,
  InputStage stage,
  InputCause cause,
});

enum PlaybackPhase { opening, playing, buffering, paused, ended, stopped }

/// Short-lived data-layer input. Never place it in an event or UI state.
final class MediaSource {
  MediaSource(
    this.uri,
    this.format, {
    this.permitsHandoff,
    this.outputRetryKey,
    this.liveEdge = false,
  });

  /// Interactive sources only. A caller must reject any echoed login data.
  /// This predicate cannot override the transport's destination checks.
  final bool Function(Uri target)? permitsHandoff;

  /// Opaque identity shared only by manual retries of the same selection.
  /// Never pass a media address, title, provider ID or account here.
  final Object? outputRetryKey;

  /// A new live tune after a server change starts at the latest complete
  /// segment. Never compare sequence numbers between unrelated servers.
  final bool liveEdge;
  final Uri uri;
  final StreamFormat format;
  @override
  String toString() => '[private media]';
}

final class Tune {
  Tune._(this.generation, this.kind);
  final int generation;
  final MediaKind kind;
  final _done = Completer<void>();
  Future<void> get cancelled => _done.future;
  bool get active => !_done.isCompleted;

  // The opening future may fail before its corresponding event is delivered.
  InputProblem? _input;
  InputProblem? get inputProblem => _input;
  UnsupportedMedia? _unsupported;
  UnsupportedMedia? get unsupported => _unsupported;
}

typedef ResolveSource = Future<MediaSource> Function(Tune tune);

typedef PlayerCapabilities = ({
  bool seek,
  bool hardwareDecoding,
  List<int> audio,
  List<int> subtitles,
});

sealed class PlayerEvent {
  const PlayerEvent(this.generation);
  final int generation;
}

final class PhaseChanged extends PlayerEvent {
  const PhaseChanged(super.generation, this.phase);
  final PlaybackPhase phase;
}

/// Only an explicit negative reply establishes that the command was rejected.
enum SeekFailure { rejected }

/// A refused live playlist refresh response, never a destination grant.
/// A player may report this only for a direct, otherwise eligible provider
/// handoff after a picture. The rejected address must not leave the adapter.
enum LiveRefreshFailure { providerHostChanged }

final class PlaybackFailed extends PlayerEvent {
  const PlaybackFailed(
    super.generation,
    this.failure, {
    this.unsupported,
    this.seekFailure,
    this.liveRefresh,
    this.inputProblem,
  });
  final LiveRefreshFailure? liveRefresh;
  final UnsupportedMedia? unsupported;
  final PlayerFailure failure;
  final SeekFailure? seekFailure;
  final InputProblem? inputProblem;
}

final class PositionChanged extends PlayerEvent {
  const PositionChanged(super.generation, this.position, {this.duration});
  final Duration? duration;
  final Duration position;
}

/// Capture only known video formats. No native diagnostics or media paths
/// can cross the player boundary through a format description.
enum VideoEncoding {
  h264('H.264'),
  hevc('HEVC'),
  av1('AV1'),
  vp9('VP9'),
  vp8('VP8'),
  mpeg2('MPEG-2'),
  mpeg4('MPEG-4'),
  mpeg1('MPEG-1'),
  vc1('VC-1'),
  theora('Theora');

  const VideoEncoding(this.label);
  final String label;
}

/// Coded pixel dimensions, independent of viewport size and pixel aspect.
typedef SourceVideo = ({
  VideoEncoding? codec,
  int? width,
  int? height,
  double? fps,
});

final class VideoChanged extends PlayerEvent {
  const VideoChanged(super.generation, this.video);
  final SourceVideo video;
}

/// A fixed vocabulary keeps media titles and arbitrary tags out of events.
enum TrackLanguage {
  english('English'),
  french('French'),
  spanish('Spanish'),
  german('German'),
  italian('Italian'),
  portuguese('Portuguese'),
  japanese('Japanese'),
  korean('Korean'),
  chinese('Chinese'),
  hindi('Hindi'),
  arabic('Arabic'),
  dutch('Dutch'),
  polish('Polish'),
  russian('Russian'),
  welsh('Welsh'),
  irish('Irish'),
  scottishGaelic('Scottish Gaelic'),
  turkish('Turkish');

  const TrackLanguage(this.label);
  final String label;
}

enum SubtitleSwitchFailure implements Exception {
  submission,
  rejected,
  unconfirmed,
}

enum DeferredPauseFailure { pause, resume }

final class TracksChanged extends PlayerEvent {
  const TracksChanged(
    super.generation,
    this.capabilities,
    this.audio,
    this.subtitle, {
    this.audioLanguages = const {},
    this.subtitleLanguages = const {},
    this.subtitleFingerprint,
    this.subtitleKnown = true,
    this.subtitleSwitchFailure,
    this.deferredPauseFailure,
    this.videoFingerprint,
    this.attachedSubtitles = const {},
    this.audioIdentities = const {},
    this.subtitleIdentities = const {},
  });

  /// Optional opaque SHA-256 digest of the active subtitle within this
  /// exact file. Never substitute the tune-local track number or language.
  final String? subtitleFingerprint;
  final Map<int, TrackLanguage> audioLanguages, subtitleLanguages;

  /// Opaque non-negative metadata fingerprints, independent of stream order. Identical
  /// tracks can have the same fingerprint. No raw tags leave the driver.
  final Map<int, int> audioIdentities, subtitleIdentities;
  final PlayerCapabilities capabilities;
  final int? audio;
  final int? subtitle;

  /// A missing selection can mean Off only after successful readback.
  final bool subtitleKnown;

  /// An embedded switch failed. The snapshot still describes the
  /// observed state and the prior preference must not be replaced.
  final SubtitleSwitchFailure? subtitleSwitchFailure;

  /// A queued pause or resume can fail independently of the switch itself.
  final DeferredPauseFailure? deferredPauseFailure;

  /// Opaque SHA-256 of a strongly identified direct video representation.
  /// A weak, missing or invalidated validator cannot support restoration.
  final String? videoFingerprint;

  /// Attached track IDs in this snapshot and SHA-256 of their exact bytes.
  final Map<int, String> attachedSubtitles;
}

/// Local identity only. Never transcode, normalise or fetch a subtitle.
abstract interface class SubtitleIdentity {
  String subtitleFileDigest(SubtitleDocument file);
}

enum SubtitleTimingFailure { invalidOffset, rejected, restore }

/// Optional on-demand capability. Both operations require the current track
/// snapshot and an active subtitle. Offsets belong to one track in one tune.
abstract interface class SubtitleTiming {
  static const limit = Duration(seconds: 30);

  Duration subtitleOffset({required TracksChanged expected});

  /// Absolute whole milliseconds. Positive delays captions, negative advances
  /// them. Zero clears only this track's correction.
  void setSubtitleOffset(Duration offset, {required TracksChanged expected});
}

abstract interface class PlayerEngine {
  Stream<PlayerEvent> get events;

  /// Resolves only on playback start. A superseding request cancels the old one.
  Future<int> open(MediaKind kind, ResolveSource resolve);
  void pause(bool paused);
  void seek(Duration position);
  void select(TrackKind kind, int? id, {TracksChanged? expected});
  void stop();
  void dispose();
}

/// Serial ownership and generation checks shared by real and scripted drivers.
/// A driver synchronously detaches all resources in release, including a load
/// in progress. Every asynchronous continuation must check its Tune.
abstract base class SessionPlayer implements PlayerEngine {
  final _events = StreamController<PlayerEvent>.broadcast();
  Tune? _current;
  Completer<int>? _opening;
  int _generation = 0;
  TracksChanged? _tracks;

  @override
  Stream<PlayerEvent> get events => _events.stream;

  void load(Tune tune, MediaSource source);
  void release();
  void setPaused(bool paused);
  void setPosition(Duration position);
  void setTrack(TrackKind kind, int? id);

  @override
  Future<int> open(MediaKind kind, ResolveSource resolve) {
    if (_events.isClosed) return Future.error(PlayerFailure.closed);
    stop();
    final tune = _current = Tune._(++_generation, kind);
    final pending = _opening = Completer<int>();
    publish(PhaseChanged(tune.generation, PlaybackPhase.opening));
    unawaited(_resolve(tune, resolve));
    return pending.future;
  }

  Future<void> _resolve(Tune tune, ResolveSource resolve) async {
    try {
      final source = await resolve(tune);
      if (tune.active) load(tune, source);
    } catch (error) {
      if (tune.active)
        fail(tune, error is PlayerFailure ? error : PlayerFailure.source);
    }
  }

  void publish(PlayerEvent event) {
    if (event.generation != _current?.generation) return;
    if (event is TracksChanged) _tracks = event;
    if (event is PhaseChanged && event.phase == PlaybackPhase.playing) {
      _opening?.complete(event.generation);
      _opening = null;
    }
    _events.add(event);
  }

  void fail(
    Tune tune,
    PlayerFailure failure, {
    UnsupportedMedia? unsupported,
    SeekFailure? seekFailure,
    LiveRefreshFailure? liveRefresh,
    InputProblem? inputProblem,
  }) {
    if (!identical(tune, _current)) return;
    tune._input = inputProblem;
    if (tune.kind == MediaKind.live &&
        (failure == PlayerFailure.unsupported ||
            failure == PlayerFailure.decode)) {
      tune._unsupported = unsupported;
    }
    _finish(
      PlaybackFailed(
        tune.generation,
        failure,
        unsupported: tune.unsupported,
        inputProblem: inputProblem,
        seekFailure: seekFailure,
        liveRefresh:
            tune.kind == MediaKind.live &&
                failure == PlayerFailure.redirectBlocked &&
                _opening == null
            ? liveRefresh
            : null,
      ),
      failure,
    );
  }

  void ended(Tune tune) {
    if (!identical(tune, _current)) return;
    if (_opening != null) return fail(tune, PlayerFailure.decode);
    _finish(
      PhaseChanged(tune.generation, PlaybackPhase.ended),
      PlayerFailure.cancelled,
    );
  }

  void _finish(PlayerEvent event, PlayerFailure reason) {
    _current!._done.complete();
    _current = null;
    _tracks = null;
    _opening?.completeError(reason);
    _opening = null;
    release();
    _events.add(event);
  }

  PlayerCapabilities get _ready {
    if (_events.isClosed) throw PlayerFailure.closed;
    if (_opening != null || _tracks == null) throw PlayerFailure.unavailable;
    return _tracks!.capabilities;
  }

  @override
  void pause(bool paused) {
    _ready;
    setPaused(paused);
  }

  @override
  void seek(Duration position) {
    if (!_ready.seek || position.isNegative) throw PlayerFailure.unsupported;
    setPosition(position);
  }

  @override
  void select(TrackKind kind, int? id, {TracksChanged? expected}) {
    // Reject even a recycled numeric ID after a new tune or track list.
    if (expected != null && !identical(expected, _tracks))
      throw PlayerFailure.cancelled;
    final tracks = _ready;
    final valid = kind == TrackKind.audio
        ? tracks.audio.contains(id)
        : id == null || tracks.subtitles.contains(id);
    if (!valid) throw PlayerFailure.unsupported;
    setTrack(kind, id);
  }

  @override
  void stop() {
    final tune = _current;
    if (tune != null) {
      _finish(
        PhaseChanged(tune.generation, PlaybackPhase.stopped),
        PlayerFailure.cancelled,
      );
    }
  }

  @override
  void dispose() {
    stop();
    _events.close();
  }
}
