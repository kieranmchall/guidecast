import 'dart:io';

import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/src/engine.dart' show Frame, framesFor, TrackDelays;
import 'package:test/test.dart';

import 'fixtures.dart';

/// A moving upper half and black lower half distinguish a real subtitle from
/// bright source pixels, and a changing image from a frozen caption overlay.
Future<void> _card(Directory directory, {bool timed = false}) async {
  String stamp(int n) => '00:00:${n.toString().padLeft(2, '0')},000';
  for (final cue in ['TEST', 'SECOND CAPTION TRACK']) {
    await File('${directory.path}/$cue.srt').writeAsString(
      [
        for (var i = timed ? 2 : 0; i < 12; i += timed ? 3 : 1)
          '${i + 1}\n${stamp(i)} --> ${stamp(i + 1)}\n$cue\n',
      ].join('\n'),
    );
  }
  final generated = await Process.run('ffmpeg', [
    '-loglevel',
    'error',
    '-i',
    'movie.mp4',
    '-i',
    'TEST.srt',
    '-i',
    'SECOND CAPTION TRACK.srt',
    '-map',
    '0:v',
    '-map',
    '0:a',
    '-map',
    '1:s',
    '-map',
    '2:s',
    '-vf',
    'drawbox=x=0:y=ih/2:w=iw:h=ih/2:color=black:t=fill',
    '-c:v',
    'mpeg4',
    // Keep the timed card compact for the local decoder.
    if (timed) ...[
      '-q:v',
      '16',
      '-c:a',
      'aac',
      '-b:a',
      '24k',
    ] else ...[
      '-c:a',
      'copy',
    ],
    '-c:s',
    'mov_text',
    '-movflags',
    '+faststart',
    'track-card.mp4',
  ], workingDirectory: directory.path);
  expect(
    generated.exitCode,
    0,
    reason: 'Generate the masked multi-track movie',
  );
  final name = timed ? 'timed.mp4' : 'movie.mp4';
  await File('${directory.path}/track-card.mp4')
      .rename('${directory.path}/$name');
}

({int motion, int cueWidth}) _sample(Frame frame) {
  final pixels = frame.rgba!;
  final middle = pixels.length ~/ 2;
  var motion = 0, white = 0;
  for (var i = 0; i < middle; i += 32) {
    motion = ((motion * 31) ^ pixels[i]).toUnsigned(31);
  }
  var left = frame.columns, right = 0;
  for (var i = middle; i < pixels.length; i += 4) {
    if (pixels[i] > 180 && pixels[i + 1] > 180 && pixels[i + 2] > 180) {
      white++;
      final column = (i ~/ 4) % frame.columns;
      if (column < left) left = column;
      if (column > right) right = column;
    }
  }
  return (motion: motion, cueWidth: white >= 16 ? right - left + 1 : 0);
}

void main() {
  test('late native changes restore only the observed track and report failed writes', () {
    var native = Duration.zero;
    var reject = false;
    final delays = TrackDelays((value) {
      if (reject) return false;
      native = value;
      return true;
    });
    const early = Duration(milliseconds: -100);
    delays.observe(1);
    delays.set(early);
    delays.switchTrack(() {}, () => 1);
    expect(native, early);
    delays.observe(2);
    expect(native, Duration.zero);
    delays.observe(null);
    delays.observe(1);
    expect(native, early);
    delays.observe(null);
    reject = true;
    var selected = false;
    delays.switchTrack(() => selected = true, () => 1);
    expect(selected, isTrue);
    reject = false;
    delays.observe(1);
    expect(native, Duration.zero);
    reject = true;
    expect(() => delays.offset, throwsA(SubtitleTimingFailure.restore));
    expect(() => delays.set(early), throwsA(SubtitleTimingFailure.rejected));
    reject = false;
    delays.set(Duration.zero);
    expect(delays.offset, Duration.zero);
    delays.set(early);
    reject = true;
    expect(
      () => delays.switchTrack(() => fail('unexpected sid change'), () => 2),
      throwsA(SubtitleTimingFailure.rejected),
    );
    expect(delays.offset, early);
  });

  final fixture = Fixtures();
  setUpAll(() async {
    await fixture.start();
    await _card(fixture.directory, timed: true);
    await _card(fixture.directory);
  });
  tearDownAll(fixture.close);
  setUp(() {
    fixture.requests.clear();
    fixture.timedReads.clear();
    fixture.peakTimedReads = 0;
  });

  void verifyTimedStream({bool replacement = false}) {
    // A demuxer can request a nonzero range on the same input, even at
    // zero delay. Never accept a second open or concurrent video requests.
    final reads = fixture.timedReads;
    expect(fixture.peakTimedReads, 1);
    expect(reads.length, inInclusiveRange(1, 2));
    expect(reads.first.ranged, isFalse);
    expect(reads.first.offset, 0);
    for (final read in reads.skip(1)) {
      expect(read.ranged, isTrue);
      expect(read.length, reads.first.length);
      expect(read.offset, inExclusiveRange(0, read.length));
    }
    expect(fixture.requests, [
      for (final _ in reads) '/timed.mp4',
      if (replacement) '/movie.mp4',
    ]);
  }

  test(
    'decoded audio changes from 330 to 660 Hz and back on one player',
    () async {
      final executable = '${fixture.directory.path}/tone-probe';
      final built = await Process.run('clang', [
        if (Platform.isMacOS) ...[
          'src/presentation.m',
          '-fobjc-arc',
          for (final framework in [
            'AppKit',
            'CoreVideo',
            'OpenGL',
            'IOSurface',
          ]) ...['-framework', framework],
          '-I/opt/homebrew/include',
          '-I/usr/local/include',
          '-L/opt/homebrew/lib',
          '-L/usr/local/lib',
        ],
        'test/tone_probe.c',
        '-lmpv',
        '-lm',
        '-lpthread',
        '-o',
        executable,
      ]);
      expect(
        built.exitCode,
        0,
        reason: 'Compile the isolated libmpv tone probe',
      );
      final measured = await Process.run(
        executable,
        const [],
        workingDirectory: fixture.directory.path,
      );
      expect(
        measured.exitCode,
        0,
        reason: 'Require three sustained frequencies on advancing media',
      );
    },
  );

  test('moving picture and two distinct subtitle tracks, then off across audio switches keep the same tune', () async {
    final player = createMpvPlayer(fixture.policy, silent: true);
    addTearDown(player.dispose);
    final events = <PlayerEvent>[];
    final history = player.events.listen(events.add);
    addTearDown(history.cancel);
    final motion = <int>{};
    int? caption;
    var shortWidth = 0;
    final pictures = framesFor(player).listen((frame) {
      if (frame == null) return;
      final sample = _sample(frame);
      // The long second line must occupy more of the masked area. A
      // stale first subtitle with a new track ID must fail this check.
      final matches = switch (caption) {
        null => sample.cueWidth == 0,
        1 => sample.cueWidth > 0,
        _ => shortWidth > 0 && sample.cueWidth > 2 * shortWidth,
      };
      if (matches) {
        if (caption == 1) shortWidth = sample.cueWidth;
        motion.add(sample.motion);
      } else {
        motion.clear();
      }
    });
    addTearDown(pictures.cancel);
    final generation = await player.open(
      MediaKind.onDemand,
      fixture.source('/movie.mp4', StreamFormat.mp4),
    );
    TracksChanged getTracks() => events.whereType<TracksChanged>().last;
    Duration position() =>
        events.whereType<PositionChanged>().lastOrNull?.position ??
        Duration.zero;
    Future<void> observe(int audio, int? subtitle) async {
      final start = position();
      final timeout = Stopwatch()..start();
      caption = subtitle;
      motion.clear();
      while (timeout.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        if (events.whereType<PlaybackFailed>().isNotEmpty) {
          fail('Track switch failed');
        }
        final selected = events.whereType<TracksChanged>().lastOrNull;
        if (selected == null ||
            selected.audio != audio ||
            selected.subtitle != subtitle) {
          motion.clear();
          continue;
        }
        final advance = position() - start;
        if (advance > timeout.elapsed + const Duration(milliseconds: 600)) {
          fail('Unexpected jump forward during a track change');
        }
        if (advance >= const Duration(milliseconds: 400) &&
            motion.length >= 3) {
          return;
        }
      }
      fail(
        'Expected changing picture with audio $audio and subtitle $subtitle',
      );
    }

    await observe(1, null);
    player.select(TrackKind.audio, 2, expected: getTracks());
    await observe(2, null);
    player.select(TrackKind.subtitle, 1, expected: getTracks());
    await observe(2, 1);
    expect(getTracks().capabilities.subtitles, [1, 2]);
    player.select(TrackKind.subtitle, 2, expected: getTracks());
    await observe(2, 2);
    player.select(TrackKind.subtitle, null, expected: getTracks());
    await observe(2, null);
    player.select(TrackKind.audio, 1, expected: getTracks());
    await observe(1, null);
    expect(events.every((event) => event.generation == generation), isTrue);
    expect(
      events.whereType<PhaseChanged>().where(
        (event) => event.phase == PlaybackPhase.opening,
      ),
      hasLength(1),
    );
    final times = events
        .whereType<PositionChanged>()
        .map((event) => event.position)
        .toList();
    for (var i = 1; i < times.length; i++) {
      expect(
        times[i] - times[i - 1],
        greaterThanOrEqualTo(const Duration(milliseconds: -125)),
      );
    }
    expect(fixture.requests, ['/movie.mp4']);
  });

  test(
    'earlier, later and reset move visible cues on uninterrupted video',
    () async {
      final player = createMpvPlayer(fixture.policy, silent: true);
      addTearDown(player.dispose);
      final timing = player as SubtitleTiming;
      final events = <PlayerEvent>[];
      final history = player.events.listen(events.add);
      addTearDown(history.cancel);
      final positions = events.whereType<PositionChanged>();
      final samples = <({int ms, bool visible, int motion})>[];
      final pictures = framesFor(player).listen((frame) {
        if (frame == null || positions.isEmpty) return;
        final sample = _sample(frame);
        samples.add((
          ms: positions.last.position.inMilliseconds,
          visible: sample.cueWidth > 0,
          motion: sample.motion,
        ));
      });
      addTearDown(pictures.cancel);

      final generation = await player.open(
        MediaKind.onDemand,
        fixture.source('/timed.mp4', StreamFormat.mp4),
      );
      final selected = player.events
          .where((e) => e is TracksChanged && e.subtitle == 1)
          .first;
      player.select(TrackKind.subtitle, 1);
      final snapshot = await selected as TracksChanged;
      final clock = Stopwatch()..start();

      // Source cues span [2,3), [5,6), [8,9). Check the middle of both
      // the shifted window and the original window on distinct moving frames.
      Future<void> check(int second, bool visible) async {
        final start = second * 1000 + 250;
        while (positions.last.position.inMilliseconds < start + 500) {
          if (clock.elapsed > const Duration(seconds: 13) ||
              events.whereType<PlaybackFailed>().isNotEmpty) {
            fail('Playback interrupted before second $second');
          }
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        final window = samples.where(
          (s) => s.ms >= start && s.ms < start + 500,
        );
        expect(
          window.map((s) => s.motion).toSet().length,
          greaterThanOrEqualTo(3),
          reason: 'Video must move in second $second',
        );
        expect(
          window.map((s) => s.visible),
          everyElement(visible),
          reason: 'Caption visibility in second $second',
        );
      }

      timing.setSubtitleOffset(const Duration(seconds: -1), expected: snapshot);
      await check(1, true);
      await check(2, false);
      timing.setSubtitleOffset(const Duration(seconds: 1), expected: snapshot);
      await check(5, false);
      await check(6, true);
      timing.setSubtitleOffset(Duration.zero, expected: snapshot);
      await check(7, false);
      await check(8, true);
      await check(9, false);
      expect(events.every((e) => e.generation == generation), isTrue);
      expect(events.whereType<TracksChanged>().map((e) => e.audio).toSet(), {
        1,
      });
      expect(
        events.whereType<PhaseChanged>().where(
          (e) => e.phase == PlaybackPhase.opening,
        ),
        hasLength(1),
      );
      verifyTimedStream();
      final times = positions.map((e) => e.position.inMilliseconds).toList();
      for (var i = 1; i < times.length; i++) {
        expect(times[i] - times[i - 1], inInclusiveRange(-125, 600));
      }
    },
  );

  test('timing redraws a paused cue without advancing the picture', () async {
    final diagnostics = MpvDiagnostics();
    final player = createMpvPlayer(
      fixture.policy,
      silent: true,
      diagnostics: diagnostics,
    );
    addTearDown(player.dispose);
    final events = <PlayerEvent>[];
    final history = player.events.listen(events.add);
    addTearDown(history.cancel);
    final timing = player as SubtitleTiming;
    final positions = events.whereType<PositionChanged>();
    final frames = framesFor(player);
    await player.open(
      MediaKind.onDemand,
      fixture.source('/timed.mp4', StreamFormat.mp4),
    );
    player.select(TrackKind.subtitle, 1);
    await frames.firstWhere(
      (frame) =>
          frame != null &&
          _sample(frame).cueWidth > 0 &&
          positions.last.position.inMilliseconds >= 2250,
    );
    final paused = player.events.firstWhere(
      (e) => e is PhaseChanged && e.phase == PlaybackPhase.paused,
    );
    player.pause(true);
    await paused;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final position = positions.last.position;
    final decoded = diagnostics.decodedFrames;
    final snapshot = events.whereType<TracksChanged>().last;
    final still = _sample((await frames.first)!);
    expect(still.cueWidth, greaterThan(0));
    for (final offset in [const Duration(seconds: 1), Duration.zero]) {
      timing.setSubtitleOffset(offset, expected: snapshot);
      final updated = await frames
          .firstWhere(
            (frame) =>
                frame != null &&
                (_sample(frame).cueWidth > 0) == (offset == Duration.zero),
          )
          .timeout(const Duration(seconds: 2));
      expect(_sample(updated!).motion, still.motion);
      expect(positions.last.position, position);
      expect(events.whereType<PhaseChanged>().last.phase, PlaybackPhase.paused);
      expect(diagnostics.decodedFrames, decoded);
    }
    verifyTimedStream();
  });

  test('a changed strong validator on a direct same-length range retires every timing binding', () async {
    final extended = await Process.run('ffmpeg', [
      '-loglevel',
      'error',
      '-stream_loop',
      '3',
      '-i',
      'movie.mp4',
      '-map',
      '0',
      '-c',
      'copy',
      '-movflags',
      '+faststart',
      'extended.mp4',
    ], workingDirectory: fixture.directory.path);
    expect(extended.exitCode, 0);
    final player = createMpvPlayer(fixture.policy, silent: true);
    addTearDown(player.dispose);
    final timing = player as SubtitleTiming;
    final tracks = player.events
        .where((event) => event is TracksChanged)
        .cast<TracksChanged>();
    Future<TracksChanged> select(int id) {
      final result = tracks.firstWhere((event) => event.subtitle == id);
      player.select(TrackKind.subtitle, id);
      return result.timeout(const Duration(seconds: 4));
    }

    final generation = await player.open(
      MediaKind.onDemand,
      (_) async => MediaSource(
        fixture.address('/extended.mp4'),
        StreamFormat.mp4,
        permitsHandoff: (_) => false,
      ),
    );
    final first = await select(1);
    expect(first.subtitleFingerprint, isNotNull);
    timing.setSubtitleOffset(const Duration(seconds: -1), expected: first);
    final held = await select(2);
    expect(held.subtitleFingerprint, isNotNull);
    timing.setSubtitleOffset(const Duration(seconds: 1), expected: held);

    fixture.rangeTag = '"replacement"';
    final changed = tracks.firstWhere(
      (event) => event.subtitle == 2 && event.subtitleFingerprint == null,
    );
    player.seek(const Duration(seconds: 37));
    final current = await changed.timeout(const Duration(seconds: 8));
    expect(fixture.observedRanges, contains(fixture.rangeTag));
    expect(current.generation, generation);
    expect(
      () => timing.setSubtitleOffset(Duration.zero, expected: held),
      throwsA(PlayerFailure.cancelled),
    );
    expect(timing.subtitleOffset(expected: current), Duration.zero);
    final other = await select(1);
    expect(other.subtitleFingerprint, isNull);
    expect(timing.subtitleOffset(expected: other), Duration.zero);
  });

  test('offsets stay with a selected track and expire with its tune', () async {
    final player = createMpvPlayer(fixture.policy, silent: true);
    addTearDown(player.dispose);
    final timing = player as SubtitleTiming;
    final tracks = player.events
        .where((e) => e is TracksChanged)
        .cast<TracksChanged>();
    Future<TracksChanged> select(int? id) {
      final next = tracks.firstWhere((e) => e.subtitle == id);
      player.select(TrackKind.subtitle, id);
      return next.timeout(const Duration(seconds: 3));
    }

    await player.open(
      MediaKind.onDemand,
      fixture.source('/timed.mp4', StreamFormat.mp4),
    );
    final first = await select(1);
    expect(first.subtitleFingerprint, matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(timing.subtitleOffset(expected: first), Duration.zero);
    for (final invalid in [
      const Duration(microseconds: 1),
      const Duration(seconds: -31),
      const Duration(seconds: 31),
    ]) {
      expect(
        () => timing.setSubtitleOffset(invalid, expected: first),
        throwsA(SubtitleTimingFailure.invalidOffset),
      );
    }
    const earlier = Duration(milliseconds: -125);
    timing.setSubtitleOffset(earlier, expected: first);
    final switching = select(2);
    expect(
      () => timing.setSubtitleOffset(Duration.zero, expected: first),
      throwsA(PlayerFailure.cancelled),
    );
    final second = await switching;
    expect(second.subtitleFingerprint, isNotNull);
    expect(second.subtitleFingerprint, isNot(first.subtitleFingerprint));
    expect(timing.subtitleOffset(expected: second), Duration.zero);
    timing.setSubtitleOffset(SubtitleTiming.limit, expected: second);
    final off = await select(null);
    expect(off.subtitleFingerprint, isNull);
    expect(
      () => timing.setSubtitleOffset(earlier, expected: off),
      throwsA(PlayerFailure.unsupported),
    );
    final again = await select(1);
    expect(
      () => timing.subtitleOffset(expected: first),
      throwsA(PlayerFailure.cancelled),
    );
    expect(again.subtitleFingerprint, first.subtitleFingerprint);
    expect(timing.subtitleOffset(expected: again), earlier);
    timing.setSubtitleOffset(Duration.zero, expected: again);
    expect(
      timing.subtitleOffset(expected: await select(2)),
      SubtitleTiming.limit,
    );
    expect(timing.subtitleOffset(expected: await select(1)), Duration.zero);
    final previous = await select(2);
    verifyTimedStream();
    await player.open(
      MediaKind.onDemand,
      fixture.source('/movie.mp4', StreamFormat.mp4),
    );
    final fresh = await select(2);
    expect(
      () => timing.setSubtitleOffset(earlier, expected: previous),
      throwsA(PlayerFailure.cancelled),
    );
    expect(fresh.subtitleFingerprint, isNull);
    expect(timing.subtitleOffset(expected: fresh), Duration.zero);
    verifyTimedStream(replacement: true);
  });
}
