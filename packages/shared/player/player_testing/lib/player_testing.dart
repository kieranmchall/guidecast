import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:player_core/player_core.dart';
import 'package:test/test.dart';

final class ScriptedPlayer extends SessionPlayer
    implements SubtitleAttachment, SubtitleIdentity {
  ScriptedPlayer({
    this.videoFingerprint,
    this.fileDigest,
    this.initialSubtitle,
  });
  final String? videoFingerprint;
  final String Function(SubtitleDocument)? fileDigest;
  final int? initialSubtitle;

  @override
  String subtitleFileDigest(SubtitleDocument file) {
    if (fileDigest == null) throw SubtitleLoadFailure.unsupported;
    return fileDigest!(file);
  }

  final _files = <int, SubtitleDocument>{};
  TracksChanged? _snapshot;

  bool _sameFile(SubtitleDocument first, SubtitleDocument second) {
    final a = first.bytes, b = second.bytes;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void attachSubtitle(
    SubtitleDocument file, {
    required TracksChanged expected,
  }) {
    if (!identical(_snapshot, expected)) throw SubtitleLoadFailure.stale;
    if (_tune?.kind != MediaKind.onDemand)
      throw SubtitleLoadFailure.unsupported;
    final same = _files.entries
        .where((e) => _sameFile(e.value, file))
        .firstOrNull;
    if (same == null && _files.length >= 8) throw SubtitleLoadFailure.limit;
    final id = same?.key ?? _files.length + 2;
    _files[id] = file;
    if (id != _subtitle) tracks(audio: _audio, subtitle: id);
  }

  final commands = <String>[];
  Tune? _tune;
  int _audio = 1;
  int? _subtitle;

  @override
  void load(Tune tune, MediaSource source) {
    _tune = tune;
    commands.add('open');
    video((
      codec: VideoEncoding.h264,
      width: 1280,
      height: 720,
      fps: 60000 / 1001,
    ));
    tracks(subtitle: initialSubtitle);
    setPaused(false);
  }

  void video(SourceVideo source) =>
      publish(VideoChanged(_tune!.generation, source));
  void tracks({int audio = 1, int? subtitle}) {
    _audio = audio;
    _subtitle = subtitle;
    final tune = _tune!;
    publish(
      _snapshot = TracksChanged(
        tune.generation,
        (
          seek: tune.kind == MediaKind.onDemand,
          hardwareDecoding: false,
          audio: const [1, 2],
          subtitles: List.unmodifiable([1, ..._files.keys]),
        ),
        audio,
        subtitle,
        videoFingerprint: tune.kind == MediaKind.onDemand
            ? videoFingerprint
            : null,
        attachedSubtitles: fileDigest == null
            ? const {}
            : Map.unmodifiable(
                _files.map(
                  (id, file) => MapEntry(id, subtitleFileDigest(file)),
                ),
              ),
      ),
    );
  }

  void stall() =>
      publish(PhaseChanged(_tune!.generation, PlaybackPhase.buffering));
  void finish() => ended(_tune!);
  void interrupt(PlayerFailure reason) => this.fail(_tune!, reason);

  @override
  void setPaused(bool paused) => publish(
    PhaseChanged(
      _tune!.generation,
      paused ? PlaybackPhase.paused : PlaybackPhase.playing,
    ),
  );

  final seeks = <Duration>[];
  void advance(Duration position, {Duration? duration}) =>
      publish(PositionChanged(_tune!.generation, position, duration: duration));

  @override
  void setPosition(Duration position) {
    seeks.add(position);
    advance(position);
  }

  @override
  void setTrack(TrackKind kind, int? id) {
    if (kind == TrackKind.audio) {
      tracks(audio: id!, subtitle: _subtitle);
    } else {
      tracks(audio: _audio, subtitle: id);
    }
  }

  @override
  void release() {
    if (_tune != null) commands.add('stop');
    _tune = null;
    _snapshot = null;
    _files.clear();
  }
}

/// Both factories use the same synthetic two-audio-track subtitled movie.
void playerContract(
  PlayerEngine Function() create,
  ResolveSource movie,
  ResolveSource live,
) {
  late PlayerEngine player;
  late List<PlayerEvent> events;
  setUp(() {
    player = create();
    events = [];
    final subscription = player.events.listen(events.add);
    addTearDown(subscription.cancel);
    addTearDown(player.dispose);
  });

  test(
    'validated cues stay in their original tune and remain selectable',
    () async {
      final receiver = player as SubtitleAttachment;
      final file = SubtitleDocument.subRip(
        Uint8List.fromList(
          utf8.encode('1\n00:00:00,000 --> 00:00:08,000\nSynthetic\n\n'),
        ),
      );
      final pending = player.events.firstWhere((e) => e is TracksChanged);
      final id = await player.open(MediaKind.onDemand, movie);
      final old = await pending as TracksChanged;
      final attached = player.events.firstWhere(
        (e) => e is TracksChanged && e.subtitle != null,
      );
      receiver.attachSubtitle(file, expected: old);
      final active = await attached as TracksChanged;
      expect(active.generation, id);
      expect(active.audio, old.audio);
      expect(
        active.capabilities.subtitles,
        containsAll([...old.capabilities.subtitles, active.subtitle]),
      );
      expect(old.capabilities.subtitles, isNot(contains(active.subtitle)));
      expect(
        () => receiver.attachSubtitle(file, expected: old),
        throwsA(SubtitleLoadFailure.stale),
      );
      final off = player.events.firstWhere(
        (e) => e is TracksChanged && e.subtitle == null,
      );
      player.select(TrackKind.subtitle, null, expected: active);
      final bare = await off as TracksChanged;
      final again = player.events.firstWhere(
        (e) => e is TracksChanged && e.subtitle == active.subtitle,
      );
      receiver.attachSubtitle(file, expected: bare);
      final restored = await again as TracksChanged;
      expect(restored.capabilities.subtitles, active.capabilities.subtitles);
      final next = player.events.firstWhere(
        (e) => e is TracksChanged && e.generation != id,
      );
      await player.open(MediaKind.onDemand, movie);
      final replacement = await next as TracksChanged;
      expect(replacement.subtitle, isNull);
      expect(replacement.capabilities.subtitles, old.capabilities.subtitles);
      expect(
        () => receiver.attachSubtitle(file, expected: restored),
        throwsA(SubtitleLoadFailure.stale),
      );
      final onAir = player.events.firstWhere(
        (e) => e is TracksChanged && e.generation != replacement.generation,
      );
      await player.open(MediaKind.live, live);
      final liveTracks = await onAir as TracksChanged;
      expect(
        () => receiver.attachSubtitle(file, expected: liveTracks),
        throwsA(SubtitleLoadFailure.unsupported),
      );
    },
  );

  test('one tune supports pause, seek, track changes and resume', () async {
    final pendingVideo = player.events.firstWhere((e) => e is VideoChanged);
    final pendingTracks = player.events.firstWhere((e) => e is TracksChanged);
    final id = await player.open(MediaKind.onDemand, movie);
    final firstVideo = await pendingVideo as VideoChanged;
    expect(firstVideo.generation, id);
    expect(firstVideo.video.codec, isNotNull);
    expect(firstVideo.video.width, greaterThan(0));
    expect(firstVideo.video.height, greaterThan(0));
    expect(firstVideo.video.fps, greaterThan(0));
    final caps = (await pendingTracks as TracksChanged).capabilities;
    expect(caps.seek, isTrue);
    expect(caps.audio, containsAll([1, 2]));
    expect(caps.subtitles, contains(1));
    final paused = player.events.firstWhere(
      (e) => e is PhaseChanged && e.phase == PlaybackPhase.paused,
    );
    player.pause(true);
    await paused;
    final changed = player.events.firstWhere(
      (e) => e is TracksChanged && e.audio == 2,
    );
    player.select(TrackKind.audio, 2);
    await changed;
    final captions = player.events.firstWhere(
      (e) => e is TracksChanged && e.subtitle == 1,
    );
    player.select(TrackKind.subtitle, 1);
    expect((await captions as TracksChanged).audio, 2);
    final off = player.events.firstWhere(
      (e) => e is TracksChanged && e.subtitle == null,
    );
    player.select(TrackKind.subtitle, null);
    expect((await off as TracksChanged).audio, 2);
    expect(
      () => player.select(TrackKind.audio, 900),
      throwsA(PlayerFailure.unsupported),
    );
    // Assert a discontinuous jump while paused. Ordinary elapsed playback
    // must never be enough to satisfy this assertion.
    const target = Duration(seconds: 7);
    final moved = player.events.firstWhere(
      (e) =>
          e is PositionChanged &&
          (e.position - target).abs() < const Duration(milliseconds: 250),
    );
    player.seek(target);
    await moved;
    expect(events.whereType<PhaseChanged>().last.phase, PlaybackPhase.paused);
    final resumed = player.events.firstWhere(
      (e) => e is PhaseChanged && e.phase == PlaybackPhase.playing,
    );
    player.pause(false);
    await resumed;
    expect(events.every((e) => e.generation == id), isTrue);
    player.stop();
    expect(() => player.pause(false), throwsA(PlayerFailure.unavailable));
  });

  test(
    'old tune stops before live replacement, live seek is refused',
    () async {
      final first = await player.open(MediaKind.onDemand, movie);
      final second = await player.open(MediaKind.live, live);
      expect(second, greaterThan(first));
      expect(
        () => player.seek(Duration.zero),
        throwsA(PlayerFailure.unsupported),
      );
      await Future<void>.delayed(Duration.zero);
      final phases = events.whereType<PhaseChanged>().map((e) => e.phase);
      expect(
        phases,
        containsAllInOrder([
          PlaybackPhase.playing,
          PlaybackPhase.stopped,
          PlaybackPhase.opening,
          PlaybackPhase.playing,
        ]),
      );
      player.stop();
    },
  );

  test(
    'superseded resolver cannot open late, cancellation is immediate',
    () async {
      final delayed = Completer<MediaSource>();
      late Tune old;
      final pending = player.open(MediaKind.live, (tune) {
        old = tune;
        return delayed.future;
      });
      final check = expectLater(pending, throwsA(PlayerFailure.cancelled));
      final next = player.open(MediaKind.live, live);
      expect(old.active, isFalse);
      delayed.completeError(StateError('private-source'));
      await check;
      final id = await next;
      expect(events.whereType<PlaybackFailed>(), isEmpty);
      expect(
        events.whereType<TracksChanged>().every((e) => e.generation == id),
        isTrue,
      );
    },
  );

  test(
    'errors are redacted and disposal invalidates pending resolution',
    () async {
      await expectLater(
        player.open(MediaKind.live, (_) async => throw StateError('secret')),
        throwsA(PlayerFailure.source),
      );
      final delayed = Completer<MediaSource>();
      final pending = player.open(MediaKind.live, (_) => delayed.future);
      final check = expectLater(pending, throwsA(PlayerFailure.cancelled));
      final done = player.events.drain<void>();
      player.dispose();
      delayed.completeError(StateError('secret'));
      await check;
      await done;
      await expectLater(
        player.open(MediaKind.live, live),
        throwsA(PlayerFailure.closed),
      );
      expect(events.join(), isNot(contains('secret')));
    },
  );
}
