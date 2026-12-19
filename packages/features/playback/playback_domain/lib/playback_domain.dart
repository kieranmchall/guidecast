import 'subtitle_matching.dart';

export 'stream_problem.dart';

/// The provider's episode ID is independent of list order and display number.
typedef EpisodeSelection = ({
  String id,
  String title,
  int? season,
  int? number,
});

/// Keep only an unambiguous movie year from a catalogue year or release date.
/// DateTime normalises overflows, so check the calendar components as well.
int? movieReleaseYear(String? value) {
  if (value == null || (value.length != 4 && value.length != 10)) return null;
  final match = _releaseDate.firstMatch(value);
  if (match == null) return null;
  final year = int.parse(match[1]!);
  if (match[2] == null) return year;
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final date = DateTime.utc(year, month, day);
  return date.year == year && date.month == month && date.day == day
      ? year
      : null;
}

final _releaseDate = RegExp(r'^([1-9][0-9]{3})(?:-([0-9]{2})-([0-9]{2}))?$');

final class OnDemandTarget {
  const OnDemandTarget(
    this.providerId,
    this.title, {
    required this.format,
    this.episode,
    this.movieYear,
    this.restart = false,
  });
  final String providerId, title;
  final String? format;
  final EpisodeSelection? episode;
  final int? movieYear;
  final bool restart;
  // Restart changes the history command, not the selected playback. Keep
  // the opaque selection token for a subsequent Retry without replaying
  // the request to clear progress.
  static final _selections = Expando<Object>();
  Object get selectionToken => _selections[this] ??= Object();

  OnDemandTarget fromStart() {
    final copy = OnDemandTarget(
      providerId,
      title,
      format: format,
      episode: episode,
      movieYear: movieYear,
      restart: true,
    );
    _selections[copy] = selectionToken;
    return copy;
  }

  String get identity {
    final row = episode;
    if (row == null) return title;
    return [
      title,
      if (row.season != null) 'Season ${row.season}',
      if (row.number != null) 'Episode ${row.number}',
      row.title,
    ].join(' · ');
  }

  String get streamId => episode?.id ?? providerId;
  static final _id = RegExp(r'^[1-9][0-9]*$');
  // The show ID is an opaque cache key, never part of a media path.
  bool get validStreamId => _id.hasMatch(streamId);
  bool get supported =>
      validStreamId &&
      const {'mp4', 'mkv'}.contains(format?.trim().toLowerCase());
}

/// Terminal display errors are separate from input format and transport.
enum VideoProblem {
  videoRegistry('VIDEO-REGISTRY'),
  videoContext('VIDEO-CONTEXT'),
  videoTexture('VIDEO-TEXTURE'),
  videoRenderer('VIDEO-RENDERER'),
  videoSurface('VIDEO-SURFACE'),
  videoDraw('VIDEO-DRAW'),
  videoConversion('VIDEO-CONVERSION'),
  videoOutput('VIDEO-OUTPUT');

  const VideoProblem(this.code);
  final String code;
}

enum OnDemandPhase {
  loading,
  playing,
  paused,
  buffering,
  failed,
  denied,
  redirectBlocked,
  unsupported,
  rejected,
  refused,
  cancelled,
  videoRegistry(VideoProblem.videoRegistry),
  videoContext(VideoProblem.videoContext),
  videoTexture(VideoProblem.videoTexture),
  videoRenderer(VideoProblem.videoRenderer),
  videoSurface(VideoProblem.videoSurface),
  videoDraw(VideoProblem.videoDraw),
  videoConversion(VideoProblem.videoConversion),
  videoOutput(VideoProblem.videoOutput),
  subtitleOff,
  subtitleOffUnconfirmed,
  subtitleTimeout,
  ended;

  const OnDemandPhase([this.videoProblem]);
  final VideoProblem? videoProblem;

  bool get terminal => switch (this) {
    loading || playing || paused || buffering => false,
    _ => true,
  };
}

/// One offer from the current tune. Identity is intentional. Two languages
/// in different episodes may have the same numeric stream ID.
final class PlaybackTrack {
  const PlaybackTrack(
    this.label, {
    required this.subtitle,
    required this.selected,
    this.canTime = false,
  });
  final String label;
  final bool subtitle, selected, canTime;
}

/// Selection only submits a command. The next track event confirms the change.
/// These codes are stable even if the order of player failures changes.
enum TrackResult {
  accepted(null),
  stale('TRACK-101'),
  denied('TRACK-102'),
  inactive('TRACK-103'),
  cancelled('TRACK-104'),
  closed('TRACK-105'),
  unavailable('TRACK-106'),
  unsupported('TRACK-107'),
  refused('TRACK-108'),
  redirectBlocked('TRACK-109'),
  providerLimit('TRACK-110'),
  serverRejected('TRACK-111'),
  authentication('TRACK-112'),
  transport('TRACK-113'),
  decode('TRACK-114'),
  source('TRACK-115'),
  videoRegistry('TRACK-116'),
  videoContext('TRACK-117'),
  videoTexture('TRACK-118'),
  videoRenderer('TRACK-119'),
  videoSurface('TRACK-120'),
  videoDraw('TRACK-121'),
  videoConversion('TRACK-124'),
  videoOutput('TRACK-122'),
  timing('TRACK-123'),
  subtitleOff('OS820'),
  subtitleOffUnconfirmed('OS821'),
  subtitleRejected('OS826'),
  subtitleUnconfirmed('OS827'),
  subtitleTimeout('OS828'),
  subtitleSubmission('OS829'),
  pauseRejected('OS830'),
  resumeRejected('OS831'),
  unknown('TRACK-199');

  const TrackResult(this.code);
  final String? code;
}

String signedSeconds(Duration offset) {
  final value = offset.inMilliseconds;
  final sign = value > 0 ? '+' : '';
  final seconds = (value / Duration.millisecondsPerSecond)
      .toStringAsFixed(3)
      .replaceFirst(RegExp(r'0{1,2}$'), '');
  return '$sign$seconds';
}

enum TimingAction { read, earlier, later, reset }

enum TimingProblem {
  stale('TIME-101'),
  inactive('TIME-102'),
  denied('TIME-103'),
  invalid('TIME-104'),
  rejected('TIME-105'),
  restore('TIME-106'),
  readUnknown('TIME-200'),
  readInvalid('TIME-201'),
  readBusy('TIME-202'),
  readClosed('TIME-203'),
  readFinished('TIME-204'),
  readStorage('TIME-205'),
  readMigration('TIME-206'),
  saveUnknown('TIME-300'),
  saveInvalid('TIME-301'),
  saveBusy('TIME-302'),
  saveClosed('TIME-303'),
  saveFinished('TIME-304'),
  saveStorage('TIME-305'),
  saveMigration('TIME-306'),
  unknown('TIME-199');

  const TimingProblem(this.code);
  final String code;
}

typedef TimingResult = ({Duration? offset, TimingProblem? problem});

abstract interface class SubtitleAdjustment {
  TimingResult timing(PlaybackTrack track, Duration? value);
}

abstract interface class TrackSelection {
  TrackResult selectTrack(PlaybackTrack choice);
}

/// Only failed automatic commands appear here. A missing match is normal.
typedef TrackRestoreFailures = ({TrackResult? audio, TrackResult? subtitle});

/// Public playback state. Identity comes from the authorised catalogue row,
/// never from the player or its media tags. An update replaces all fields,
/// including values which became unavailable during a quality change.
final class PlaybackInformation {
  const PlaybackInformation(
    this.generation,
    this.identity, {
    this.tracks,
    this.savedSubtitleProblem,
    this.trackProblem,
    this.pauseProblem,
    this.restoreFailures,
    this.codec,
    this.width,
    this.height,
    this.fps,
  });
  final int generation;
  final String identity;
  final List<PlaybackTrack>? tracks;
  final TrackRestoreFailures? restoreFailures;
  final SubtitleSearchProblem? savedSubtitleProblem;
  final TrackResult? trackProblem, pauseProblem;
  PlaybackInformation withTracks(
    List<PlaybackTrack> choices, {
    SubtitleSearchProblem? savedSubtitleProblem,
    TrackResult? trackProblem,
    TrackResult? pauseProblem,
    TrackRestoreFailures? restoreFailures,
  }) => PlaybackInformation(
    generation,
    identity,
    tracks: choices,
    savedSubtitleProblem: savedSubtitleProblem,
    trackProblem: trackProblem,
    pauseProblem: pauseProblem,
    restoreFailures: restoreFailures,
    codec: codec,
    width: width,
    height: height,
    fps: fps,
  );
  final String? codec;
  final int? width, height;
  final double? fps;

  String get format {
    final rate = fps;
    final resolution = width != null && height != null
        ? '$width × $height'
        : 'Resolution unavailable';
    final frames = rate == null || !rate.isFinite || rate <= 0
        ? 'Frame rate unavailable'
        : '${rate.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '')} fps';
    return [codec ?? 'Codec unavailable', resolution, frames].join(' · ');
  }
}

/// The host translates local history errors without forwarding exception text.
enum ProgressCause {
  invalid('01'),
  busy('02'),
  closed('03'),
  finished('04'),
  storage('05'),
  migration('06'),
  inaccessible('07'),
  unknown('00');

  const ProgressCause(this.suffix);
  final String suffix;
}

enum ResumeStep {
  read('W1'),
  open('W4'),
  restart('W5'),
  unavailable('R101'),
  timeout('R102'),
  rejected('R103'),
  ended('R104'),
  interrupted('R105'),
  unknown('R100');

  const ResumeStep(this.code);
  final String code;
}

final class ResumeFailure implements Exception {
  const ResumeFailure(this.step, [this.cause]);
  final ResumeStep step;
  final ProgressCause? cause;
  String get code => switch (step) {
    ResumeStep.read || ResumeStep.open || ResumeStep.restart =>
      '${step.code}${(cause ?? ProgressCause.unknown).suffix}',
    _ => step.code,
  };
}

typedef OnDemandProgress = ({
  ResumeFailure? resumeFailure,
  PlaybackInformation? information,
  OnDemandPhase phase,
  Duration position,
  Duration? duration,
  bool seek,
});

extension OnDemandControls on OnDemandProgress {
  /// A time alone does not establish that this stream supports seeking.
  Duration? get seekLimit {
    final total = duration;
    if (!seek || total == null || total <= Duration.zero) return null;
    return phase == OnDemandPhase.playing || phase == OnDemandPhase.paused
        ? total
        : null;
  }
}

/// Opaque embedded track keys. Null means no explicit choice.
typedef ResumeTracks = ({String? audio, String? subtitle});

/// Bound by the host to a single authorised movie or episode.
typedef PlaybackHistory = ({
  Duration? resume,
  ResumeTracks tracks,
  void Function(ResumeTracks tracks) rememberTracks,
  void Function(Duration position, Duration? duration) observe,
  void Function() flush,
  void Function(bool ended) finish,
});

/// A playback route may outlive the engine, e.g. a retry or next episode.
/// Revalidate its selection even while the transport has no active stream.
abstract interface class PlaybackAccess {
  Stream<void> get accessChanges;
}

enum LiveAccessFailure {
  unavailable('L101'),
  invalid('L102'),
  busy('L103'),
  closed('L104'),
  finished('L105'),
  storage('L106'),
  migration('L107'),
  unknown('L100');

  const LiveAccessFailure(this.code);
  final String code;
}

abstract interface class LiveAccess implements PlaybackAccess {
  LiveAccessFailure? restriction(LiveChannel channel);

  /// First local denial for this attempt, retained until the owner stops it.
  LiveAccessFailure? get accessFailure;
}

abstract interface class OnDemandSession implements TrackSelection {
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed);
  void pause(bool value);
  void seek(Duration position);
  void stop();
}

/// Local provider identity only. No address or account data crosses this API.
final class LiveChannel {
  LiveChannel(String id, {String? label}) : this._(id, label, null);

  /// Only an explicit choice in a still-current search may include a hidden
  /// channel. This predicate cannot grant access to a protected listing.
  LiveChannel.fromSearch(
    String id, {
    required String label,
    required bool Function() current,
  }) : this._(id, label, current);
  final bool Function()? searchCurrent;

  LiveChannel._(this.id, this.label, this.searchCurrent) {
    if (!RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}$').hasMatch(id)) {
      throw const FormatException('Invalid channel identity');
    }
  }
  final String id;
  final String? label;
}

enum LiveFormat { hls, transportStream }

enum LiveOperation {
  open('1'),
  refresh('2'),
  player('3');

  const LiveOperation(this.code);
  final String code;
}

enum LiveFailureStage { unknown, response, manifest, tracks, render, startup }

/// Explicit values are permanent. Never derive a support code from enum order.
enum LiveCause {
  unknown(LiveFailureStage.unknown, '00'),
  missing(LiveFailureStage.response, '01'),
  mediaType(LiveFailureStage.response, '02'),
  masterPlaylist(LiveFailureStage.manifest, '03'),
  oversized(LiveFailureStage.manifest, '04'),
  invalidEncoding(LiveFailureStage.manifest, '05'),
  invalidHeader(LiveFailureStage.manifest, '06'),
  invalidSequence(LiveFailureStage.manifest, '07'),
  invalidTargetDuration(LiveFailureStage.manifest, '08'),
  targetLimit(LiveFailureStage.manifest, '09'),
  missingDuration(LiveFailureStage.manifest, '10'),
  missingSegment(LiveFailureStage.manifest, '11'),
  afterEnd(LiveFailureStage.manifest, '12'),
  empty(LiveFailureStage.manifest, '13'),
  alternateRendition(LiveFailureStage.manifest, '14'),
  key(LiveFailureStage.manifest, '15'),
  byteRange(LiveFailureStage.manifest, '16'),
  discontinuity(LiveFailureStage.manifest, '17'),
  initMap(LiveFailureStage.manifest, '18'),
  unknownFeature(LiveFailureStage.manifest, '19'),
  trackLimit(LiveFailureStage.tracks, '20'),
  frameLimit(LiveFailureStage.render, '21'),
  emptyInput(LiveFailureStage.startup, '22'),
  playerError(LiveFailureStage.startup, '23'),
  startupTimeout(LiveFailureStage.startup, '24'),
  earlyEnd(LiveFailureStage.startup, '25');

  const LiveCause(this.stage, this.code);
  final LiveFailureStage stage;
  final String code;
}

final class LiveIncompatibility {
  const LiveIncompatibility(this.format, this.operation, this.cause);
  final LiveFormat format;
  final LiveOperation operation;
  final LiveCause cause;
  String get code {
    final prefix = format == LiveFormat.hls ? 'H' : 'T';
    return '$prefix${operation.code}${cause.code}';
  }
}

/// Only a provider rotation during playback enters this recovery path.
enum LiveReconnectProblem {
  providerHostChanged(LiveOperation.refresh, LiveFailureStage.response, 'H226'),
  redirectBlocked(LiveOperation.open, LiveFailureStage.unknown, 'H127');

  const LiveReconnectProblem(this.operation, this.stage, this.code);
  final LiveOperation operation;
  final LiveFailureStage stage;
  final String code;
}

/// Optional detail on a refused redirect, never a permission to reuse it.
abstract interface class LiveRecoverySource {
  bool get providerHostChanged;
  Stream<LiveEvent> startAtLiveEdge(LiveChannel channel);
}

enum LiveEvent {
  playing,
  buffering,
  interrupted,
  incompatible,
  rejected,
  blocked,
  redirectBlocked,
  providerLimit,
  failed,
}

/// A failed tune may provide a fixed terminal output cause before release.
abstract interface class VideoFailureSource {
  VideoProblem? get videoProblem;
}

/// One attempt at a time. Stop invalidates pending resolution synchronously.
abstract interface class LiveTransport implements TrackSelection {
  PlaybackInformation? get information;
  LiveIncompatibility? get incompatibility;
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format);
  void stop();
}
