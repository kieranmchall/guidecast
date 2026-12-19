import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';

import 'destination.dart';
import 'subtitle_identity.dart';
import 'unsupported.dart';

part 'native.dart';
part 'output_recovery.dart';
part 'transport.dart';
part 'input_problem.dart';

/// Only fixed categories may leave the transport, never response data.
enum MediaStage { connection, headers, response, stream }

/// Operation in progress when a request started. An in-flight read can
/// finish after a seek command without belonging to that seek.
enum MediaOperation { open, read, reposition, seekRead }

/// Facts about the refused target, never an address or a new permission.
enum RedirectDetail {
  providerHostChange,
  providerPortChange,
  providerSchemeChange,
  onwardRedirect,
  unsafeReference,
}

/// Fixed reasons only. No origin, credentials, HTTP values or exception text.
enum MediaRefusal {
  localPolicy,
  tls,
  missingRedirect,
  emptyRedirect,
  invalidRedirect,
  crossOrigin,
  sameOriginPolicy,
  redirectLimit,
  backoff,
  rateLimit,
  restricted,
}

/// Independent of the decoder. Fixed, non-sensitive fallback diagnostics.
enum VideoOutput {
  gpu(1, null),
  software(0, null),
  noRegistry(-1, 'VIDEO-REGISTRY'),
  noGraphicsContext(-2, 'VIDEO-CONTEXT'),
  registrationFailed(-3, 'VIDEO-TEXTURE'),
  rendererUnavailable(-4, 'VIDEO-RENDERER'),
  surfaceUnavailable(-5, 'VIDEO-SURFACE'),
  renderFailed(-6, 'VIDEO-DRAW'),
  unknown(-7, 'VIDEO-OUTPUT');

  const VideoOutput(this.nativeValue, this.code);
  final int nativeValue;
  final String? code;
}

/// Optional per-engine observation for the trusted single-tune smoke check.
final class MpvDiagnostics {
  VideoOutput? _output;
  VideoOutput? get output => _output;
  int _textureFrames = 0;

  /// Unique images acquired by the Flutter raster thread.
  int get textureFrames => _textureFrames;

  /// Synchronous notification for the first fresh picture of each active tune.
  void Function(int generation)? onFirstFrame;

  // Per tune. A redraw, repeat or metadata update is not a decoded picture.
  int _frames = 0, _seek = 0;
  bool _delegatedOpen = false;
  bool? _delegatedRange;
  // The single-seek verifier must await the native command reply.
  bool? _seekAccepted;
  bool? get seekAccepted => _seekAccepted;
  bool get delegatedOpen => _delegatedOpen;
  // Null until a validated range request initiated after the last seek.
  // False if even one such response came from the original provider.
  bool? get delegatedRange => _delegatedRange;
  int get decodedFrames => _frames;
  MediaRefusal? _refusal;
  MediaRefusal? get refusal => _refusal;
  RedirectDetail? _redirectDetail;
  RedirectDetail? get redirectDetail => _redirectDetail;
  MediaOperation? _failureOperation;
  MediaOperation? get failureOperation => _failureOperation;
  bool? _delegatedResponse;
  bool? get delegatedResponse => _delegatedResponse;
  MediaStage? _failureStage;
  MediaStage? get failureStage => _failureStage;

  UnsupportedMedia? _unsupported;

  /// Fixed operation, stage and cause for an incompatible live stream.
  /// Null on other failures and after the next tune begins.
  String? get unsupportedResult => _unsupported?.result;
}

PlayerEngine createMpvPlayer(
  OriginPolicy policy, {
  bool silent = false,
  MpvDiagnostics? diagnostics,
  bool useEnvironmentProxy = false,
}) => _Engine(policy, silent, diagnostics, useEnvironmentProxy);

typedef Frame = ({
  Uint8List? rgba,
  int? textureId,
  int columns,
  int rows,
  int sourceColumns,
  int sourceRows,
});

/// Change only the render target. Keep the same decoder and its
/// unmodified display size (including the source pixel aspect).
void composeFor(PlayerEngine player, double? ratio) {
  final engine = player as _Engine;
  if (engine._ratio == ratio) return;
  engine._ratio = ratio;
  engine._currentPlayback?._resized = true;
}

// mpv's default sub-pos is the bottom of its render target. Text already
// includes a lower margin, so leave it in place until the surface reports
// an obstruction within the fitted picture.
const _captionBottom = 100;

void positionCaptionsFor(PlayerEngine player, double? bottom) {
  (player as _Engine)._captionPosition = bottom == null
      ? _captionBottom
      : (bottom * _captionBottom).floor().clamp(0, _captionBottom);
}

/// Only an attached software picture applies backpressure. A passive
/// observer (for example, the diagnostics harness) never owes a reply.
final class SoftwareDelivery {
  SoftwareDelivery({Duration Function()? now}) {
    final clock = Stopwatch()..start();
    _now = now ?? () => clock.elapsed;
  }

  // An absent completion cannot stall rendering or block input indefinitely.
  static const deadline = Duration(milliseconds: 125);
  late final Duration Function() _now;
  int _displays = 0;
  Uint8List? _pending;
  // Weak keys identify in-flight and queued frames without retaining any
  // old raster. A newer draw is still valid until seek, stop or retune.
  final _epochs = Expando<Object>();
  Object _epoch = Object();

  bool valid(Uint8List pixels) => identical(_epochs[pixels], _epoch);
  Duration _sent = Duration.zero;

  void attach([Uint8List? replay]) {
    _displays++;
    if (replay != null && valid(replay) && _pending == null) sent(replay);
  }

  void detach() {
    if (--_displays == 0) _pending = null;
  }

  void sent(Uint8List pixels) {
    _epochs[pixels] = _epoch;
    if (_displays == 0) return;
    _pending = pixels;
    _sent = _now();
  }

  // Each software draw has a distinct buffer. A late release from a
  // previous picture or tune must never release its successor.
  bool complete(Uint8List pixels) {
    if (!identical(_pending, pixels)) return false;
    _pending = null;
    return true;
  }

  void reset() {
    _pending = null;
    _epoch = Object();
  }

  bool defer({required bool playing, required bool redraw}) {
    if (_pending == null || !playing || redraw) return false;
    return _now() - _sent < deadline;
  }
}

bool validFor(PlayerEngine player, Uint8List pixels) =>
    (player as _Engine)._delivery.valid(pixels);

void completeFor(
  PlayerEngine player,
  Uint8List pixels, {
  required bool failed,
}) {
  final engine = player as _Engine;
  engine._delivery.complete(pixels);
  // One consumer completing (or going away) must not mask failure of the
  // same current picture on a second display, including a paused replay.
  if (!failed || !identical(engine._latest?.rgba, pixels)) return;
  final tune = engine._currentPlayback?.tune;
  if (tune == null || !tune.active) return;
  // The native output reason remains available independently.
  engine.fail(tune, PlayerFailure.videoConversion);
}

Stream<Frame?> framesFor(PlayerEngine player, {bool display = false}) {
  final engine = player as _Engine;
  return Stream<Frame?>.multi((controller) {
    if (display) engine._delivery.attach(engine._latest?.rgba);
    controller.add(engine._latest);
    final subscription = engine._frames.stream.listen(
      controller.add,
      onDone: controller.close,
    );
    controller.onCancel = () {
      if (display) engine._delivery.detach();
      return subscription.cancel();
    };
  });
}

const _softwareRasterLimit = (columns: 1920, rows: 1080);
const _chunk = 65536;
const _switchedToSoftware = 2;
const _poll = Duration(milliseconds: 8);

bool matchesNativeSubtitle(TracksChanged expected, int status) =>
    expected.subtitleKnown && status >= 0 && status == (expected.subtitle ?? 0);

/// A property reply confirms processing only. The newly observed sid must
/// identify the requested embedded track in the current track list.
SubtitleSwitchFailure? embeddedSwitchFailure({
  required int requested,
  required bool rejected,
  required int status,
  required List<int> available,
}) {
  if (rejected) return SubtitleSwitchFailure.rejected;
  if (status != requested || !available.contains(requested)) {
    return SubtitleSwitchFailure.unconfirmed;
  }
  return null;
}

DeferredPauseFailure? deferredPauseFailure(bool paused, int result) =>
    result >= 0
    ? null
    : paused
    ? DeferredPauseFailure.pause
    : DeferredPauseFailure.resume;

PlayerFailure? subtitleRetirementFailure(int result) => switch (result) {
  0 => null,
  -1 => PlayerFailure.subtitleOff,
  _ => PlayerFailure.subtitleOffUnconfirmed,
};

SubtitleLoadFailure attachmentFailure(int code) => switch (code) {
  -1 => SubtitleLoadFailure.size,
  -2 => SubtitleLoadFailure.unsupported,
  -3 => SubtitleLoadFailure.track,
  -4 => SubtitleLoadFailure.limit,
  -5 => SubtitleLoadFailure.registration,
  -6 => SubtitleLoadFailure.allocation,
  -7 => SubtitleLoadFailure.reader,
  -8 => SubtitleLoadFailure.restoreReader,
  -9 => SubtitleLoadFailure.load,
  _ => SubtitleLoadFailure.unknown,
};

final class _Engine extends SessionPlayer
    implements SubtitleTiming, SubtitleAttachment, SubtitleIdentity {
  @override
  String subtitleFileDigest(SubtitleDocument file) => subtitleDigest(file);

  _Engine(
    this._policy,
    this._silent,
    this._diagnostics,
    this._useEnvironmentProxy,
  );
  final bool _useEnvironmentProxy;
  final MpvDiagnostics? _diagnostics;
  final OriginPolicy _policy;
  final bool _silent;
  final _frames = StreamController<Frame?>.broadcast();
  final _delivery = SoftwareDelivery();
  Frame? _latest;
  // A renderer lost mid-stream may disable the last active track. Only the
  // next explicit open uses this fallback, and it never initiates a request.
  final _retry = OutputRetry();
  double? _ratio;
  int _captionPosition = _captionBottom;
  _Playback? _currentPlayback;

  @override
  Future<int> open(MediaKind kind, ResolveSource resolve) {
    // A failed resolver can terminate the next tune before load runs.
    _diagnostics?._unsupported = null;
    return super.open(kind, resolve);
  }

  @override
  void load(Tune tune, MediaSource source) {
    _diagnostics?._output = null;
    _diagnostics?._textureFrames = 0;
    _diagnostics?._frames = 0;
    _diagnostics?._seek = 0;
    _diagnostics?._delegatedOpen = false;
    _diagnostics?._delegatedRange = null;
    _diagnostics?._seekAccepted = null;
    _diagnostics?._redirectDetail = null;
    _diagnostics?._failureOperation = null;
    _diagnostics?._delegatedResponse = null;
    _diagnostics?._failureStage = null;
    _diagnostics?._refusal = null;
    if (!_policy.allows(source.uri)) {
      _diagnostics?._refusal = MediaRefusal.localPolicy;
      throw PlayerFailure.refused;
    }
    final playback = _currentPlayback = _Playback(
      this,
      tune,
      _MediaInput(
        _policy,
        source,
        kind: tune.kind,
        useEnvironmentProxy: _useEnvironmentProxy,
      ),
    );
    unawaited(playback.start());
  }

  @override
  void release() {
    _delivery.reset();
    _currentPlayback?.close();
    _currentPlayback = null;
    _latest = null;
    _frames.add(null);
  }

  @override
  void dispose() {
    super.dispose();
    _frames.close();
  }

  void _send(int op, int value) {
    if (_command(_currentPlayback!.handle, op, value) < 0)
      throw PlayerFailure.unsupported;
  }

  @override
  void setPaused(bool paused) {
    final playback = _currentPlayback!;
    if (playback._switching != null) {
      playback._pauseRequest = paused;
      return;
    }
    _send(0, paused ? 1 : 0);
    if (playback._tracks?.deferredPauseFailure != null) {
      playback._lastTracks = null;
    }
  }

  @override
  void setPosition(Duration position) {
    _send(1, position.inMilliseconds);
    // Keep an already presented image until the replacement arrives, but
    // never replay or finish a pre-seek software conversion.
    if (_latest?.rgba != null) _latest = null;
    _delivery.reset();
    _diagnostics?._seek++;
    _diagnostics?._delegatedRange = null;
    _diagnostics?._seekAccepted = null;
  }

  @override
  void setTrack(TrackKind kind, int? id) {
    final playback = _currentPlayback!;
    // SessionPlayer may still hold the prior published capabilities between
    // invalidating a representation and observing the next native snapshot.
    if (playback._tracks == null) throw PlayerFailure.cancelled;
    if (kind == TrackKind.audio) return _send(2, id ?? 0);
    final previous = playback._tracks!;
    final embedded =
        id != null &&
        playback.tune.kind == MediaKind.onDemand &&
        !playback._attached.containsKey(id);
    var sid = -1;
    int read() {
      // switchTrack's immediate readback cannot wait on a queued switch.
      // Observe the new selection and restore its delay only on reply.
      if (playback._switching != null) return -1;
      return sid = _status(playback.handle, 3);
    }

    if (id != null &&
        playback.tune.kind == MediaKind.onDemand &&
        previous.subtitle == id) {
      // A matching display alone cannot confirm a deliberate re-selection.
      if (!playback._matchesSubtitle(previous)) throw PlayerFailure.cancelled;
      if (previous.subtitleSwitchFailure != null) playback._invalidateTracks();
      return;
    }
    playback.delays.selectSubtitle(
      id,
      read: read,
      embedded: embedded,
      command: (op, value) {
        // Retire the snapshot before a change, even if Off is unconfirmed.
        playback._invalidateTracks();
        playback._resized = true;
        if (!embedded) return _command(playback.handle, op, value);
        final result = _command(playback.handle, 7, value);
        playback._submissionFailed = result < 0;
        if (result >= 0) {
          playback._switching = value;
          playback._externalPossible =
              playback._attempted &&
              sid != 0 &&
              (playback._attached.containsKey(sid) ||
                  !previous.capabilities.subtitles.contains(sid));
          playback._switchDeadline = Timer(_timeout, () {
            if (playback.tune.active && playback._switching != null) {
              fail(playback.tune, PlayerFailure.subtitleTimeout);
            }
          });
        }
        return result;
      },
    );
  }

  @override
  void attachSubtitle(
    SubtitleDocument file, {
    required TracksChanged expected,
  }) {
    final playback = _currentPlayback;
    if (playback == null ||
        !playback.tune.active ||
        !playback._matchesSubtitle(expected)) {
      throw SubtitleLoadFailure.stale;
    }
    if (playback.tune.kind != MediaKind.onDemand ||
        (playback._phase != PlaybackPhase.playing &&
            playback._phase != PlaybackPhase.paused) ||
        (playback.input.source.format != StreamFormat.mp4 &&
            playback.input.source.format != StreamFormat.mkv)) {
      throw SubtitleLoadFailure.unsupported;
    }
    final track = playback._loadSubtitle(file);
    try {
      setTrack(TrackKind.subtitle, track);
    } on SubtitleTimingFailure {
      throw SubtitleLoadFailure.delay;
    } on PlayerFailure {
      throw SubtitleLoadFailure.selection;
    }
    playback._resized = true;
  }

  _Playback _checkTiming(TracksChanged expected) {
    final playback = _currentPlayback;
    if (playback == null || !playback._matchesSubtitle(expected)) {
      throw PlayerFailure.cancelled;
    }
    if (playback.tune.kind != MediaKind.onDemand ||
        expected.subtitle == null ||
        !expected.capabilities.subtitles.contains(expected.subtitle)) {
      throw PlayerFailure.unsupported;
    }
    return playback;
  }

  @override
  Duration subtitleOffset({required TracksChanged expected}) =>
      _checkTiming(expected).delays.offset;

  @override
  void setSubtitleOffset(Duration offset, {required TracksChanged expected}) {
    final playback = _checkTiming(expected);
    playback.delays.set(offset);
  }
}

/// mpv exposes a single global delay. Bind it to the observed selection,
/// which may lag a command or change independently of a command.
final class TrackDelays {
  TrackDelays(this._write);
  final bool Function(Duration) _write;
  final _saved = <int, Duration>{};
  int? _active;
  bool _failed = false;
  Duration _applied = Duration.zero;

  Duration get offset {
    if (_failed) throw SubtitleTimingFailure.restore;
    return _applied;
  }

  bool _apply(Duration value) {
    if (value == _applied) return true;
    if (!_write(value)) return false;
    _applied = value;
    return true;
  }

  void observe(int? id) {
    // Keep a rejected restore visible until reset or a different selection.
    // Polling the same sid must not resubmit a failed write.
    if (_active == id) return;
    _active = id;
    final target = _saved[id] ?? Duration.zero;
    _failed = !_apply(target);
    if (_failed && target != Duration.zero) _apply(Duration.zero);
  }

  void forgetFile() {
    _saved.clear();
    _failed = !_apply(Duration.zero);
  }

  void selectSubtitle(
    int? target, {
    required int Function() read,
    required int Function(int, int) command,
    bool embedded = false,
  }) {
    if (target != null && target > 0 && read() == target) return;
    switchTrack(
      () {
        if (target == null) {
          final result = command(6, 0);
          if (subtitleRetirementFailure(result) case final failure?)
            throw failure;
        } else if (command(3, target) < 0) {
          if (embedded) throw SubtitleSwitchFailure.submission;
          throw PlayerFailure.unsupported;
        }
      },
      () {
        // Only a positively observed track may restore a saved delay.
        final sid = read();
        return sid > 0 ? sid : null;
      },
    );
  }

  void switchTrack(void Function() select, int? Function() read) {
    if (!_apply(Duration.zero)) throw SubtitleTimingFailure.rejected;
    _active = null;
    _failed = false;
    try {
      select();
    } finally {
      // A failed delay restore never turns a successful sid change into a
      // failed selection. The timing reader reports the separate problem.
      observe(read());
    }
  }

  void set(Duration value) {
    final active = _active;
    if (active == null) throw PlayerFailure.cancelled;
    if (value < -SubtitleTiming.limit ||
        value > SubtitleTiming.limit ||
        value.inMicroseconds % Duration.microsecondsPerMillisecond != 0) {
      throw SubtitleTimingFailure.invalidOffset;
    }
    if (!_apply(value)) throw SubtitleTimingFailure.rejected;
    _failed = false;
    if (value == Duration.zero) {
      _saved.remove(active);
    } else {
      _saved[active] = value;
    }
  }
}

/// A successful software draw can be a resize or caption redraw before
/// the decoder has supplied any picture. Reset with each playback.
final class FrameSequence {
  int _decoded = 0;
  int get decoded => _decoded;

  bool present({required bool fresh}) {
    if (fresh) _decoded++;
    return _decoded > 0;
  }
}

/// The native bridge distinguishes a rejected command from a decoder error.
/// Keep the existing broad failure and verifier result for older consumers.
bool handleSeekReply(
  int event,
  SessionPlayer player,
  Tune tune,
  MpvDiagnostics? diagnostics,
) {
  if (event != 4 && event != -2) return false;
  if (!tune.active) return true;
  diagnostics?._seekAccepted = event == 4;
  if (event == -2) {
    player.fail(tune, PlayerFailure.decode, seekFailure: SeekFailure.rejected);
  }
  return true;
}

/// Periodic timers report the number of elapsed intervals, including ticks
/// that were not delivered while the isolate was busy. Sample at the first
/// available callback after ten intervals, without a catch-up burst.
final class ObservationCadence {
  int? _last;
  bool due(int tick) {
    final last = _last;
    if (last != null && tick - last < 10) return false;
    _last = tick;
    return true;
  }
}

final class _Playback {
  _Playback(this.engine, this.tune, this.input)
    : _startup = tune.kind == MediaKind.live
          ? LiveStartup(input.source.format)
          : null;
  final LiveStartup? _startup;
  final _Engine engine;
  final Tune tune;
  final _MediaInput input;
  Pointer<Void> handle = nullptr;
  Pointer<Uint8> _buffer = nullptr, _pixels = nullptr;
  int _pixelBytes = 0;
  int? _texture;
  late VideoOutput _output;
  late final _recovery = OutputRecovery(_outputFailed);
  bool _retried = false;
  void _outputFailed() {
    if (!tune.active) return;
    if (!_retried && _recovery.waiting) {
      engine._retry.arm(input.source.outputRetryKey, _output);
    }
    engine.fail(tune, _output.failure);
  }

  void _startupFailed(UnsupportedMedia? detail) {
    if (!tune.active) return;
    if (_recovery.waiting) return _outputFailed();
    if (detail != null) engine._diagnostics?._unsupported = detail;
    engine.fail(tune, PlayerFailure.decode, unsupported: detail);
  }

  final _pictures = FrameSequence();
  final _observations = ObservationCadence();
  bool _resized = false;
  int _captionPosition = _captionBottom;
  Timer? _clock, _deadline;
  bool _pumping = false, _started = false, _ready = false;
  int? _switching;
  bool _submissionFailed = false;
  bool _externalPossible = false;
  bool? _pauseRequest;
  Timer? _switchDeadline;
  int _offset = 0, _consumed = 0;
  List<int> _pending = const [];
  int get id => tune.generation;

  void _readOutput() {
    final value = _status(handle, 20);
    _texture = value == VideoOutput.gpu.nativeValue ? _selected(21) : null;
    _output = VideoOutput.values.firstWhere(
      (v) => v.nativeValue == value,
      orElse: () => VideoOutput.unknown,
    );
    engine._diagnostics?._output = _output;
  }

  Future<void> start() async {
    try {
      final prior = engine._retry.take(input.source.outputRetryKey);
      _retried = prior < 0;
      await input.start().timeout(_timeout);
      if (!tune.active) return;
      engine._diagnostics?._delegatedOpen = input.delegatedOpen;
      _buffer = malloc<Uint8>(_chunk);
      final failure = calloc<Int>();
      late final int reason;
      try {
        handle = _create(
          switch (input.source.format) {
            StreamFormat.transportStream || StreamFormat.hls => 0,
            StreamFormat.mp4 => 1,
            StreamFormat.mkv => 2,
          },
          tune.kind == MediaKind.live ? -1 : input.length,
          engine._silent ? 1 : 0,
          prior,
          failure,
        );
        reason = failure.value;
      } finally {
        calloc.free(failure);
      }
      if (handle == nullptr) {
        if (reason < 0 || _retried) {
          _output = VideoOutput.values.firstWhere(
            (v) => v.nativeValue == (reason < 0 ? reason : prior),
          );
          engine._diagnostics?._output = _output;
          return _outputFailed();
        }
        throw PlayerFailure.unavailable;
      }
      _readOutput();
      if (_retried) _recovery.begin(paused: true);
      _deadline = Timer(_timeout, () => _startupFailed(_startup?.deadline()));
      _clock = Timer.periodic(_poll, _tick);
    } catch (error) {
      _failure(error, MediaOperation.open);
    }
  }

  void _failure(Object error, MediaOperation operation) {
    if (!tune.active) return;
    engine._diagnostics?._redirectDetail = input.redirectDetail;
    engine._diagnostics?._failureOperation = operation;
    engine._diagnostics?._delegatedResponse = input.stage == MediaStage.response
        ? input.delegatedResponse
        : null;
    engine._diagnostics?._failureStage = input.stage;
    if (error == PlayerFailure.unsupported) {
      engine._diagnostics?._unsupported = input.unsupported;
    }
    if (error is TlsException || error == PlayerFailure.refused) {
      engine._diagnostics?._refusal = error is TlsException
          ? MediaRefusal.tls
          : input.refusal;
    }
    engine.fail(
      tune,
      error == PlayerFailure.refused
          ? input.refusalFailure
          : error is PlayerFailure
          ? error
          : error is TlsException
          ? PlayerFailure.refused
          : PlayerFailure.transport,
      inputProblem: input.problem(error),
      liveRefresh: operation == MediaOperation.read && _pictures.decoded > 0
          ? input.liveRefresh
          : null,
      unsupported: error == PlayerFailure.unsupported
          ? input.unsupported
          : null,
    );
  }

  Future<void> _pump() async {
    _pumping = true;
    var operation = MediaOperation.read;
    try {
      while (tune.active) {
        final requested = _want(handle);
        if (requested < 0) return;
        if (requested == input.length) {
          _feed(handle, requested, _buffer, 0);
          return;
        }
        if (requested != _offset) {
          final diagnostics = engine._diagnostics;
          final seek = diagnostics?._seek;
          operation = (seek ?? 0) > 0
              ? MediaOperation.seekRead
              : MediaOperation.reposition;
          final file = input.subtitles;
          final delegated = await input.reposition(requested);
          if (!tune.active) return;
          if (!identical(file, input.subtitles)) {
            // A queued embedded switch can itself be waiting on these
            // bytes. Never synchronously query that core. If the previous
            // selection might be external we cannot establish Off, so fail
            // before feeding a single replacement byte.
            final pending = _switching != null;
            if (pending && _externalPossible) {
              throw PlayerFailure.subtitleOffUnconfirmed;
            }
            final sid = pending ? null : _selected(3);
            final embedded =
                sid != null &&
                !_attached.containsKey(sid) &&
                _tracks?.capabilities.subtitles.contains(sid) == true;
            _invalidateTracks();
            if (!pending && _attempted && !embedded) {
              // If the old file cannot be detached, stop before a single
              // replacement byte enters the same decoder.
              final result = _command(handle, 6, 0);
              if (subtitleRetirementFailure(result) case final failure?) {
                throw failure;
              }
              _resized = true;
            }
            _attached.clear();
            // The switch cleared the global delay before submission.
            // Pending switches only need to forget the prior track map.
            delays.forgetFile();
          }
          operation = MediaOperation.read;
          if (diagnostics != null &&
              requested > 0 &&
              seek != 0 &&
              seek == diagnostics._seek) {
            diagnostics._delegatedRange =
                delegated && (diagnostics._delegatedRange ?? true);
          }
          _pending = const [];
          _offset = requested;
          _consumed = 0;
          continue;
        }
        if (_consumed == _pending.length) {
          final bytes = await input.next();
          if (!tune.active) return;
          if (bytes == null) {
            _startup?.endOfInput(_offset);
            _feed(handle, requested, _buffer, 0);
            return;
          }
          _pending = bytes;
          _consumed = 0;
          continue;
        }
        final count = min(_chunk, _pending.length - _consumed);
        _buffer.asTypedList(count).setRange(0, count, _pending, _consumed);
        final accepted = _feed(handle, requested, _buffer, count);
        if (accepted == 0) return;
        _offset += accepted;
        _consumed += accepted;
      }
    } catch (error) {
      _failure(error, operation);
    } finally {
      _pumping = false;
    }
  }

  void _tick(Timer timer) {
    if (!tune.active) return;
    try {
      if (!_pumping) unawaited(_pump());
      if (!tune.active) return;
      while (true) {
        final event = _event(handle);
        if (event == 0) break;
        if (event == 1 && !_started) {
          _started = true;
        } else if (event == 2) {
          if (!_ready) {
            _ready = true;
            if (_observations.due(timer.tick)) _observe();
          }
        } else if (event == 5 || event == -3) {
          final requested = _switching;
          if (requested == null) throw PlayerFailure.decode;
          _switchDeadline?.cancel();
          _switchDeadline = null;
          _switching = null;
          // A rejected deferred control is independent of the sid reply.
          // Publish both outcomes with the actual native selection and phase.
          final paused = _pauseRequest;
          _pauseRequest = null;
          final pauseFailure = paused == null
              ? null
              : deferredPauseFailure(
                  paused,
                  _command(handle, 0, paused ? 1 : 0),
                );
          _observe(
            requested: requested,
            rejected: event == -3,
            pauseFailure: pauseFailure,
          );
        } else if (_startup?.event(event) case final detail?) {
          return _startupFailed(detail);
        } else if (event == 3) {
          if (_recovery.waiting) return _outputFailed();
          return engine.ended(tune);
        } else if (handleSeekReply(event, engine, tune, engine._diagnostics)) {
          if (!tune.active) return;
        } else {
          throw PlayerFailure.decode;
        }
      }
      // Property reads and drawing can both synchronously wait on the
      // player core. Only drain events and pump until it acknowledges sid.
      if (_ready && _switching == null) {
        if (_observations.due(timer.tick)) _observe();
        _render();
      }
    } catch (error) {
      if (_recovery.waiting) return _outputFailed();
      engine.fail(
        tune,
        PlayerFailure.decode,
        unsupported: error == PlayerFailure.unsupported
            ? input.unsupported
            : null,
      );
    }
  }

  int? _selected(int key) {
    final value = _status(handle, key);
    return value <= 0 ? null : value;
  }

  PlaybackPhase? _phase;
  int? _lastPosition;
  // A tune owns its files, independent of the embedded ordinal namespace.
  // Re-select an identical document without retaining any more native state.
  final _attached = <int, String>{};
  bool _attempted = false;
  int _loadSubtitle(SubtitleDocument file) {
    final digest = subtitleDigest(file);
    for (final entry in _attached.entries) {
      if (entry.value == digest) return entry.key;
    }
    final count = _status(handle, 8);
    if (count < 1) throw SubtitleLoadFailure.track;
    if (UnsupportedChecks.tracks(count + 1) != null)
      throw SubtitleLoadFailure.limit;
    final bytes = file.bytes;
    late final Pointer<Uint8> data;
    try {
      data = malloc<Uint8>(bytes.length);
    } catch (_) {
      throw SubtitleLoadFailure.allocation;
    }
    final int track;
    try {
      data.asTypedList(bytes.length).setAll(0, bytes);
      _attempted = true;
      track = _attach(handle, data, bytes.length);
    } finally {
      malloc.free(data);
    }
    if (track <= 0) throw attachmentFailure(track);
    if (_tracks!.capabilities.subtitles.contains(track) ||
        _attached.containsKey(track)) {
      throw SubtitleLoadFailure.track;
    }
    _attached[track] = digest;
    return track;
  }

  String? _lastTracks;
  TracksChanged? _tracks;
  void _invalidateTracks() {
    _tracks = null;
    _lastTracks = null;
  }

  bool _matchesSubtitle(TracksChanged expected) {
    if (!identical(expected, _tracks)) return false;
    if (matchesNativeSubtitle(expected, _status(handle, 3))) return true;
    _invalidateTracks();
    return false;
  }

  late final delays = TrackDelays((value) {
    if (_command(handle, 5, value.inMilliseconds) < 0) return false;
    _resized = true;
    return true;
  });

  SourceVideo? _lastVideo;
  void _observeVideo() {
    final fps = _frameRate(handle);
    final SourceVideo video = (
      width: _selected(9),
      height: _selected(10),
      fps: fps.isFinite && fps > 0 ? fps : null,
      codec: switch (_status(handle, 11)) {
        1 => VideoEncoding.h264,
        2 => VideoEncoding.hevc,
        3 => VideoEncoding.av1,
        4 => VideoEncoding.vp9,
        5 => VideoEncoding.vp8,
        6 => VideoEncoding.mpeg2,
        7 => VideoEncoding.mpeg4,
        8 => VideoEncoding.mpeg1,
        9 => VideoEncoding.vc1,
        10 => VideoEncoding.theora,
        _ => null,
      },
    );
    if (video != _lastVideo) {
      _lastVideo = video;
      engine.publish(VideoChanged(id, video));
    }
  }

  // Keep the player's existing decode failure and fallback semantics.
  Never _limit(UnsupportedCause cause) {
    input.unsupported = UnsupportedMedia(
      input.source.format,
      UnsupportedOperation.player,
      cause,
    );
    engine._diagnostics?._unsupported = input.unsupported;
    throw PlayerFailure.unsupported;
  }

  void _observe({
    int? requested,
    bool rejected = false,
    DeferredPauseFailure? pauseFailure,
  }) {
    _observeVideo();
    final count = _status(handle, 8);
    if (UnsupportedChecks.tracks(count) case final limit?) _limit(limit);
    // Explicit native code order, independent of the public enum order.
    const languages = [
      TrackLanguage.english,
      TrackLanguage.french,
      TrackLanguage.spanish,
      TrackLanguage.german,
      TrackLanguage.italian,
      TrackLanguage.portuguese,
      TrackLanguage.japanese,
      TrackLanguage.korean,
      TrackLanguage.chinese,
      TrackLanguage.hindi,
      TrackLanguage.arabic,
      TrackLanguage.dutch,
      TrackLanguage.polish,
      TrackLanguage.russian,
      TrackLanguage.welsh,
      TrackLanguage.irish,
      TrackLanguage.scottishGaelic,
      TrackLanguage.turkish,
    ];
    final audioLanguages = <int, TrackLanguage>{},
        subtitleLanguages = <int, TrackLanguage>{};
    final audio = <int>[], subtitles = <int>[];
    final indices = <int, int>{};
    for (var i = 0; i < count; i++) {
      final track = _track(handle, i);
      if (track == 0) continue;
      if (track < 0 && _attempted) {
        // Never turn an unrecognised external track into an embedded one.
        final expectedOrigin = _attached.containsKey(-track) ? 1 : 0;
        if (_external(handle, i) != expectedOrigin) continue;
      }
      if (tune.kind == MediaKind.onDemand &&
          (track > 0 || !_attached.containsKey(-track))) {
        indices[track] = i;
      }
      final code = _language(handle, i);
      if (code > 0 && code <= languages.length) {
        final labels = track > 0 ? audioLanguages : subtitleLanguages;
        labels[track.abs()] = languages[code - 1];
      }
      if (track > 0) audio.add(track);
      if (track < 0) subtitles.add(-track);
    }
    final PlayerCapabilities caps = (
      seek:
          tune.kind == MediaKind.onDemand &&
          input.length > 0 &&
          _status(handle, 4) == 1,
      hardwareDecoding: _status(handle, 5) == 1,
      audio: List.unmodifiable(audio),
      subtitles: List.unmodifiable(subtitles),
    );
    final aid = _selected(2), status = _status(handle, 3);
    final sid = status > 0 ? status : null;
    final fingerprint = '$caps/$aid/$status/$audioLanguages/$subtitleLanguages';
    if (fingerprint != _lastTracks) {
      delays.observe(sid);
      _lastTracks = fingerprint;
      // Inspect metadata only on a changed snapshot, never on each tick.
      final audioKeys = <int, int>{}, subtitleKeys = <int, int>{};
      for (final entry in indices.entries) {
        final keys = entry.key > 0 ? audioKeys : subtitleKeys;
        keys[entry.key.abs()] = _trackIdentity(handle, entry.value);
      }
      engine.publish(
        _tracks = TracksChanged(
          id,
          caps,
          aid,
          sid,
          audioLanguages: Map.unmodifiable(audioLanguages),
          subtitleLanguages: Map.unmodifiable(subtitleLanguages),
          subtitleKnown: status >= 0,
          deferredPauseFailure: pauseFailure,
          subtitleSwitchFailure: _submissionFailed
              ? SubtitleSwitchFailure.submission
              : requested == null
              ? null
              : embeddedSwitchFailure(
                  requested: requested,
                  rejected: rejected,
                  status: status,
                  available: subtitles,
                ),
          videoFingerprint: tune.kind == MediaKind.onDemand
              ? input.subtitles?.videoFingerprint
              : null,
          attachedSubtitles: Map.unmodifiable(_attached),
          subtitleFingerprint:
              tune.kind == MediaKind.onDemand && subtitles.contains(sid)
              ? input.subtitles?.fingerprint(sid, external: _attached[sid])
              : null,
          audioIdentities: Map.unmodifiable(audioKeys),
          subtitleIdentities: Map.unmodifiable(subtitleKeys),
        ),
      );
      _submissionFailed = false;
    }
    final phase = switch (_status(handle, 1)) {
      1 => PlaybackPhase.paused,
      2 => PlaybackPhase.buffering,
      _ => PlaybackPhase.playing,
    };
    if (phase == PlaybackPhase.playing) {
      _startup?.started();
      _deadline?.cancel();
    }
    _recovery.pause(phase == PlaybackPhase.paused);
    // The pause flag and the last displayed frame can both change in the
    // same observation. Report that frame before acknowledging the pause.
    // Continue sampling while paused so seeks and any drift remain visible.
    if (phase == PlaybackPhase.paused) _publishPosition();
    if (_phase != phase) {
      _phase = phase;
      engine.publish(PhaseChanged(id, phase));
    }
    if (phase != PlaybackPhase.paused) _publishPosition();
  }

  void _publishPosition() {
    final position = _status(handle, 0);
    if (position >= 0 && position != _lastPosition) {
      _lastPosition = position;
      final total = tune.kind == MediaKind.onDemand ? _status(handle, 13) : -1;
      engine.publish(
        PositionChanged(
          id,
          Duration(milliseconds: position),
          duration: total > 0 ? Duration(milliseconds: total) : null,
        ),
      );
    }
  }

  void _render() {
    final sourceW = _status(handle, 6), sourceH = _status(handle, 7);
    if (sourceW <= 0 || sourceH <= 0) return;
    const pixelLimit = 4096 * 2160;
    if (UnsupportedChecks.frame(sourceW, sourceH) case final limit?) {
      _limit(limit);
    }
    // Preserve vertical resolution and subtitle metrics whenever the existing
    // pixel budget permits. Never modify mpv's source dimension properties.
    final ratio = engine._ratio;
    var h = ratio == null
        ? sourceH
        : min(sourceH, sqrt(pixelLimit / ratio).floor());
    var w = ratio == null ? sourceW : (h * ratio).round();
    if (UnsupportedChecks.frame(w, h) case final limit?) _limit(limit);
    if (_captionPosition != engine._captionPosition) {
      _captionPosition = engine._captionPosition;
      // Subtitle placement must never interrupt the active playback session.
      if (_command(handle, 4, _captionPosition) >= 0) _resized = true;
    }
    final texture = _texture;
    if (texture != null) {
      final result = _draw(handle, w, h, nullptr, _resized ? 1 : 0);
      _resized = false;
      final diagnostics = engine._diagnostics;
      if (result == _switchedToSoftware || result < 0) {
        _readOutput();
        _recovery.begin(paused: _phase == PlaybackPhase.paused);
        engine._latest = null;
        engine._frames.add(null);
        if (result < 0 || _phase == PlaybackPhase.buffering)
          return _outputFailed();
        return;
      }
      if (diagnostics != null) diagnostics._textureFrames = _status(handle, 22);
      if (result == 0) return;
      final fresh = _status(handle, 12) == 1;
      if (!_recovery.present(fresh: fresh)) return;
      if (!_pictures.present(fresh: fresh)) return;
      diagnostics?._frames = _pictures.decoded;
      final frame = (
        textureId: texture,
        rgba: null,
        sourceColumns: sourceW,
        sourceRows: sourceH,
        columns: w,
        rows: h,
      );
      if (engine._latest != frame) {
        engine._latest = frame;
        engine._frames.add(frame);
      }
      if (fresh && _pictures.decoded == 1 && tune.active)
        diagnostics?.onFirstFrame?.call(id);
      return;
    }
    // Leave mpv's pending update intact for the next poll. Controls,
    // input, observations, recovery and the GPU path continue as usual.
    if (engine._delivery.defer(
      playing: _phase == PlaybackPhase.playing && !_recovery.waiting,
      redraw: _resized,
    ))
      return;
    // Bound CPU work only when a Mac cannot use the GPU. Keep original
    // stream metadata in _observeVideo, including the actual resolution.
    if (Platform.isMacOS &&
        (w > _softwareRasterLimit.columns || h > _softwareRasterLimit.rows)) {
      final scale = min(
        _softwareRasterLimit.columns / w,
        _softwareRasterLimit.rows / h,
      );
      w = max(1, (w * scale).round());
      h = max(1, (h * scale).round());
    }
    final length = w * h * 4;
    if (length != _pixelBytes) {
      if (_pixels != nullptr) malloc.free(_pixels);
      _pixels = nullptr;
      _pixels = malloc<Uint8>(length);
      _pixelBytes = length;
    }
    final result = _draw(handle, w, h, _pixels, _resized ? 1 : 0);
    _resized = false;
    if (result < 0) return _outputFailed();
    if (result == 1) {
      final fresh = _status(handle, 12) == 1;
      if (!_recovery.present(fresh: fresh)) return;
      if (!_pictures.present(fresh: fresh)) return;
      engine._diagnostics?._frames = _pictures.decoded;
      final pixels = Uint8List.fromList(_pixels.asTypedList(length));
      // Reserve before asynchronous stream delivery, not on receipt.
      engine._delivery.sent(pixels);
      engine._latest = (
        textureId: null,
        rgba: pixels,
        sourceColumns: sourceW,
        sourceRows: sourceH,
        columns: w,
        rows: h,
      );
      if (engine._frames.hasListener) engine._frames.add(engine._latest);
      if (fresh && _pictures.decoded == 1 && tune.active) {
        engine._diagnostics?.onFirstFrame?.call(id);
      }
    }
  }

  void close() {
    _recovery.cancel();
    _switchDeadline?.cancel();
    _clock?.cancel();
    _deadline?.cancel();
    input.close();
    if (handle != nullptr) _destroy(handle);
    if (_buffer != nullptr) malloc.free(_buffer);
    if (_pixels != nullptr) malloc.free(_pixels);
  }
}
