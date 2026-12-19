part of 'android_playback_test.dart';

/// Test-only driver for the app's AndroidPlayback guard. Resolved sources
/// never enter the codec. The debug host only accepts a numeric lease.
final class _FixturePlayer extends SessionPlayer {
  final feed = AndroidVideoFeed();
  _Probe? _active;
  Timer? _watchdog;
  late Future<_Failure?> released = Future.value();
  _Failure? failure;

  @override
  void load(Tune tune, MediaSource source) => unawaited(_start(tune));

  Future<void> _start(Tune tune) async {
    final previous = await released;
    if (!tune.active) return;
    if (previous != null) {
      failure = previous;
      fail(tune, PlayerFailure.videoOutput);
      return;
    }
    failure = null;
    final generation = tune.generation;
    bool ready = false, progressing = false;
    int last = 0, offset = 0;
    void reject(_Failure reason) {
      if (!tune.active) return;
      failure = reason;
      fail(tune, switch (reason) {
        _Failure.extractOpen => PlayerFailure.source,
        _Failure.extractTrack ||
        _Failure.audioUnavailable ||
        _Failure.noCodec => PlayerFailure.unsupported,
        _Failure.audioOpen ||
        _Failure.audioInput ||
        _Failure.audioInputTimeout ||
        _Failure.audioOutput ||
        _Failure.audioTime ||
        _Failure.audioFormat ||
        _Failure.audioEvidence ||
        _Failure.audioPcm ||
        _Failure.audioEndInput ||
        _Failure.audioEndOutput ||
        _Failure.audioDrainTimeout ||
        _Failure.extractSample ||
        _Failure.configure ||
        _Failure.input ||
        _Failure.inputTimeout ||
        _Failure.endInput ||
        _Failure.endOutput ||
        _Failure.drainTimeout ||
        _Failure.output => PlayerFailure.decode,
        _Failure.invalid ||
        _Failure.bind ||
        _Failure.unbind => PlayerFailure.videoSurface,
        _ => PlayerFailure.videoOutput,
      });
    }

    void arm() {
      _watchdog?.cancel();
      _watchdog = Timer(_Probe.deadline, () => reject(_Failure.stalled));
    }

    // The generated pictures alternate every five 100 ms frames. Submission
    // alone, a repeated timestamp or a single rendered frame cannot open.
    final probe = _active = _Probe(
      output: feed,
      onFailure: reject,
      onEnd: () => ended(tune),
      onCleared: () {
        if (!tune.active) return;
        // A fresh codec starts its timestamps at the first keyframe again.
        // Preserve the session clock across bindings.
        if (progressing) offset += last;
        last = 0;
        if (progressing) {
          progressing = false;
          publish(PhaseChanged(generation, PlaybackPhase.buffering));
          arm();
        }
      },
      onRendered: (stamp) {
        if (!ready || !tune.active || stamp <= last) return;
        final previous = last;
        last = stamp;
        if (!progressing) {
          if (previous == 0 || _picture(previous) == _picture(stamp)) return;
          progressing = true;
          publish(PhaseChanged(generation, PlaybackPhase.playing));
        }
        arm();
        publish(
          PositionChanged(generation, Duration(microseconds: offset + stamp)),
        );
      },
    );
    try {
      await probe.start();
      if (!tune.active) return;
      ready = true;
      publish(
        VideoChanged(generation, const (
          codec: VideoEncoding.vp8,
          width: 160,
          height: 96,
          fps: 10.0,
        )),
      );
      arm();
    } on _Failure catch (error) {
      reject(error);
    }
  }

  @override
  void release() {
    _watchdog?.cancel();
    final probe = _active;
    _active = null;
    if (probe != null) released = _release(probe);
  }

  Future<_Failure?> _release(_Probe probe) async {
    try {
      await probe.close();
      return null;
    } on _Failure catch (error) {
      return error;
    }
  }

  @override
  void dispose() {
    super.dispose();
    feed.close();
  }

  @override
  void setPaused(bool paused) => throw PlayerFailure.unsupported;
  @override
  void setPosition(Duration position) => throw PlayerFailure.unsupported;
  @override
  void setTrack(TrackKind kind, int? id) => throw PlayerFailure.unsupported;
}

bool _picture(int stamp) => ((stamp - 1) ~/ 500000).isEven;
