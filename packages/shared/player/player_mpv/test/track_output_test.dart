import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/src/engine.dart'
    show
        Frame,
        framesFor,
        TrackDelays,
        attachmentFailure,
        matchesNativeSubtitle,
        embeddedSwitchFailure,
        deferredPauseFailure,
        subtitleRetirementFailure;
import 'package:test/test.dart';

import 'fixtures.dart';

// Six dim blocks encode the source quarter-second (0–47) in the lower
// half. They never enter the motion hash or reach the caption threshold.
const _bits = 6;
const _block = 16;

// Leave a full block between the clock and the picture. Otherwise MPEG-4
// compression can change the last rows of an entirely stationary picture.
final _clockFilter = [
  for (var bit = 0; bit < _bits; bit++)
    'drawbox=x=${bit * _block}:y=ih/2+$_block:w=$_block:h=$_block:color=0x606060:t=fill:'
        "enable='bitand(floor(t*4),${1 << bit})'",
].join(',');

int _quarter(Frame frame) {
  final row = frame.rows ~/ 2 + _block + _block ~/ 2;
  var value = 0;
  for (var bit = 0; bit < _bits; bit++) {
    final column = bit * _block + _block ~/ 2;
    if (frame.rgba![(row * frame.columns + column) * 4] > 48) {
      value |= 1 << bit;
    }
  }
  return value;
}

/// A moving upper half and dark lower half distinguish a real subtitle from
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
    [
      'drawbox=x=0:y=ih/2:w=iw:h=ih/2:color=black:t=fill',
      if (timed) _clockFilter,
    ].join(','),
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

  test('explicit Off requires a command and positive confirmation even when sid cannot be read', () {
    const caps = (
      seek: true,
      hardwareDecoding: false,
      audio: [1],
      subtitles: [1],
    );
    const off = TracksChanged(1, caps, 1, null);
    const unknown = TracksChanged(1, caps, 1, null, subtitleKnown: false);
    const active = TracksChanged(1, caps, 1, 1);
    expect(matchesNativeSubtitle(off, 0), isTrue);
    expect(matchesNativeSubtitle(off, -1), isFalse);
    expect(matchesNativeSubtitle(unknown, 0), isFalse);
    expect(matchesNativeSubtitle(unknown, -1), isFalse);
    expect(matchesNativeSubtitle(active, -1), isFalse);
    expect(matchesNativeSubtitle(active, 1), isTrue);

    var delay = Duration.zero;
    final delays = TrackDelays((value) {
      delay = value;
      return true;
    });
    const early = Duration(milliseconds: -500);
    delays.observe(1);
    delays.set(early);
    int status = -1, result = -2;
    final sent = <(int, int)>[];
    void choose(int? id) => delays.selectSubtitle(
      id,
      read: () => status,
      command: (op, value) {
        sent.add((op, value));
        return result;
      },
    );
    expect(() => choose(null), throwsA(PlayerFailure.subtitleOffUnconfirmed));
    expect(sent, [(6, 0)]);
    expect(delay, Duration.zero);
    expect(() => delays.set(early), throwsA(PlayerFailure.cancelled));
    status = 1;
    result = -1;
    expect(() => choose(null), throwsA(PlayerFailure.subtitleOff));
    expect(delay, early);
    choose(1);
    expect(sent, [(6, 0), (6, 0)]);
    status = 0;
    result = 0;
    choose(null);
    expect(sent, [(6, 0), (6, 0), (6, 0)]);
    expect(delay, Duration.zero);
    expect(() => delays.set(early), throwsA(PlayerFailure.cancelled));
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

  test(
    'every timed frame carries its quarter without adding motion or captions',
    () async {
      // Match the 216-line fixture's alignment within a 16-row block.
      // Encode the clock together with a frozen picture so compression
      // artefacts on either side of the boundary cannot fake movement.
      const width = _bits * _block;
      const height = 88;
      const length = width * height * 4;
      final encoded = await Process.run('ffmpeg', [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=black:s=${width}x$height:r=24:d=12',
        '-vf',
        _clockFilter,
        '-c:v',
        'mpeg4',
        '-q:v',
        '16',
        'clock.mp4',
      ], workingDirectory: fixture.directory.path);
      expect(encoded.exitCode, 0);
      final decoded = await Process.run(
        'ffmpeg',
        [
          '-loglevel',
          'error',
          '-i',
          'clock.mp4',
          '-pix_fmt',
          'rgba',
          '-f',
          'rawvideo',
          'pipe:1',
        ],
        workingDirectory: fixture.directory.path,
        stdoutEncoding: null,
      );
      expect(decoded.exitCode, 0);
      final frames = decoded.stdout as List<int>;
      expect(frames, hasLength(12 * 24 * length));
      final pixels = Uint8List(length);
      final Frame still = (
        textureId: null,
        rgba: pixels,
        sourceColumns: width,
        sourceRows: height,
        columns: width,
        rows: height,
      );
      final blank = _sample(still);
      for (var frame = 0; frame < 12 * 24; frame++) {
        pixels.setRange(0, length, frames, frame * length);
        expect(_quarter(still), frame ~/ 6, reason: 'Frame $frame');
        expect(_sample(still), blank);
      }
    },
  );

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

  test('failed sid submission restores the previous delay without waiting for a reply', () {
    final applied = <Duration>[];
    final delays = TrackDelays((value) {
      applied.add(value);
      return true;
    });
    const correction = Duration(milliseconds: -250);
    delays.observe(2);
    delays.set(correction);
    expect(
      () => delays.selectSubtitle(
        1,
        embedded: true,
        read: () => 2,
        command: (op, id) => -1,
      ),
      throwsA(SubtitleSwitchFailure.submission),
    );
    expect(applied, [correction, Duration.zero, correction]);
    expect(delays.offset, correction);
  });
  test('deferred control errors distinguish pause and resume', () {
    expect(deferredPauseFailure(false, -1), DeferredPauseFailure.resume);
    expect(deferredPauseFailure(true, -1), DeferredPauseFailure.pause);
    for (final paused in [true, false]) {
      expect(deferredPauseFailure(paused, 0), isNull);
    }
  });

  test('embedded switches require both accepted command and authoritative readback', () {
    SubtitleSwitchFailure? result(
      int status, {
      bool rejected = false,
      List<int> tracks = const [1, 2],
    }) => embeddedSwitchFailure(
      requested: 2,
      rejected: rejected,
      status: status,
      available: tracks,
    );
    expect(result(2), isNull);
    expect(result(2, rejected: true), SubtitleSwitchFailure.rejected);
    for (final state in [-1, 0, 1]) {
      expect(result(state), SubtitleSwitchFailure.unconfirmed);
    }
    expect(result(2, tracks: const [1]), SubtitleSwitchFailure.unconfirmed);
  });

  test('native subtitle attachment results never lose the failure stage', () {
    expect(subtitleRetirementFailure(0), isNull);
    expect(subtitleRetirementFailure(-1), PlayerFailure.subtitleOff);
    expect(subtitleRetirementFailure(-2), PlayerFailure.subtitleOffUnconfirmed);
    expect(
      [for (int i = 1; i <= 10; i++) attachmentFailure(-i)],
      [
        SubtitleLoadFailure.size,
        SubtitleLoadFailure.unsupported,
        SubtitleLoadFailure.track,
        SubtitleLoadFailure.limit,
        SubtitleLoadFailure.registration,
        SubtitleLoadFailure.allocation,
        SubtitleLoadFailure.reader,
        SubtitleLoadFailure.restoreReader,
        SubtitleLoadFailure.load,
        SubtitleLoadFailure.unknown,
      ],
    );
  });

  for (final mkv in [false, true]) {
    test(
      'memory subtitles switch and redraw paused ${mkv ? "MKV without tracks" : "MP4 with tracks"}',
      () async {
        if (mkv) {
          final result = await Process.run('ffmpeg', [
            '-loglevel',
            'error',
            '-y',
            '-i',
            'timed.mp4',
            '-map',
            '0:v',
            '-map',
            '0:a:0',
            '-c',
            'copy',
            'movie.mkv',
          ], workingDirectory: fixture.directory.path);
          expect(result.exitCode, 0);
        }
        final player = createMpvPlayer(fixture.policy, silent: true);
        addTearDown(player.dispose);
        final cues = player as SubtitleAttachment;
        final timing = player as SubtitleTiming;
        final events = <PlayerEvent>[];
        final history = player.events.listen(events.add);
        addTearDown(history.cancel);
        final tracks = events.whereType<TracksChanged>();
        final phases = events.whereType<PhaseChanged>();
        final times = events.whereType<PositionChanged>();
        final motion = <int>{};
        int width = -1;
        final frames = framesFor(player).listen((frame) {
          if (frame == null) return;
          final image = _sample(frame);
          width = image.cueWidth;
          motion.add(image.motion);
        });
        addTearDown(frames.cancel);
        Future<void> wait(String step, bool Function() ok) async {
          final clock = Stopwatch()..start();
          while (!ok()) {
            if (clock.elapsed > const Duration(seconds: 4) ||
                events.whereType<PlaybackFailed>().isNotEmpty) {
              fail(
                'Timed out at $step (width $width, ${motion.length} pictures, ${tracks.lastOrNull?.subtitle} selected)',
              );
            }
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        }

        final generation = await player.open(
          MediaKind.onDemand,
          mkv
              ? fixture.source('/movie.mkv', StreamFormat.mkv)
              : fixture.source('/timed.mp4', StreamFormat.mp4),
        );
        await wait(
          'initial',
          () =>
              motion.length >= 4 &&
              width == 0 &&
              times.isNotEmpty &&
              tracks.isNotEmpty,
        );
        final initial = tracks.last;
        expect(initial.capabilities.subtitles, mkv ? <int>[] : [1, 2]);
        SubtitleDocument file(String text) => SubtitleDocument.subRip(
          Uint8List.fromList(
            utf8.encode('1\n00:00:00,000 --> 00:00:11,000\n$text\n\n'),
          ),
        );
        final short = file('AAA'), long = file('MMMMMMMMMMM');
        motion.clear();
        cues.attachSubtitle(short, expected: initial);
        await wait(
          'first',
          () => tracks.last.subtitle != null && motion.length >= 4 && width > 0,
        );
        final first = tracks.last;
        expect(first.subtitle, mkv ? 1 : 3);
        final narrow = width;
        expect(first.subtitleFingerprint, mkv ? isNull : isNotNull);
        expect(initial.videoFingerprint, mkv ? isNull : isNotNull);
        expect(first.videoFingerprint, initial.videoFingerprint);
        final identity = player as SubtitleIdentity;
        expect(first.attachedSubtitles, {
          first.subtitle: identity.subtitleFileDigest(short),
        });
        expect(
          () => cues.attachSubtitle(long, expected: initial),
          throwsA(SubtitleLoadFailure.stale),
        );
        const early = Duration(milliseconds: -500);
        timing.setSubtitleOffset(early, expected: first);
        player.pause(true);
        await wait('pause', () => phases.last.phase == PlaybackPhase.paused);
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final held = times.last.position;
        cues.attachSubtitle(long, expected: first);
        await wait(
          'second',
          () =>
              tracks.last.subtitle == first.subtitle! + 1 && width > 2 * narrow,
        );
        final second = tracks.last;
        if (!mkv)
          expect(second.subtitleFingerprint, isNot(first.subtitleFingerprint));
        expect(timing.subtitleOffset(expected: second), Duration.zero);
        player.select(TrackKind.subtitle, null, expected: second);
        await wait(
          'off',
          () =>
              tracks.last.subtitleKnown &&
              tracks.last.subtitle == null &&
              width == 0,
        );
        final bare = tracks.last;
        expect(bare.videoFingerprint, initial.videoFingerprint);
        expect(bare.attachedSubtitles, {
          first.subtitle: identity.subtitleFileDigest(short),
          second.subtitle: identity.subtitleFileDigest(long),
        });
        expect(first.attachedSubtitles, hasLength(1));
        player.select(TrackKind.subtitle, null, expected: bare);
        expect(
          () => cues.attachSubtitle(short, expected: bare),
          throwsA(SubtitleLoadFailure.stale),
        );
        await wait(
          'confirm Off',
          () =>
              tracks.last != bare &&
              tracks.last.subtitleKnown &&
              tracks.last.subtitle == null &&
              width == 0,
        );
        cues.attachSubtitle(file('AAA'), expected: tracks.last);
        await wait(
          'return',
          () => tracks.last.subtitle == first.subtitle && width == narrow,
        );
        expect(
          tracks.last.capabilities.subtitles,
          second.capabilities.subtitles,
        );
        expect(tracks.last.subtitleFingerprint, first.subtitleFingerprint);
        expect(timing.subtitleOffset(expected: tracks.last), early);
        expect(times.last.position, held);
        motion.clear();
        player.pause(false);
        await wait(
          'resumed',
          () =>
              motion.length >= 4 &&
              times.last.position > held &&
              width == narrow,
        );
        expect(
          phases.where((e) => e.phase == PlaybackPhase.opening),
          hasLength(1),
        );
        expect(tracks.map((e) => e.audio).toSet(), {1});
        expect(events.every((e) => e.generation == generation), isTrue);
        if (!mkv) verifyTimedStream();
        final prior = tracks.last;
        player.stop();
        expect(
          () => cues.attachSubtitle(long, expected: prior),
          throwsA(SubtitleLoadFailure.stale),
        );

        if (mkv) return;
        // Reversing attachment order gives both files different native IDs.
        final replay = await player.open(
          MediaKind.onDemand,
          fixture.source('/timed.mp4', StreamFormat.mp4),
        );
        await wait('replay', () => tracks.last.generation == replay);
        cues.attachSubtitle(long, expected: tracks.last);
        await wait('long first', () => tracks.last.subtitle == first.subtitle);
        expect(tracks.last.subtitleFingerprint, second.subtitleFingerprint);
        cues.attachSubtitle(short, expected: tracks.last);
        await wait(
          'short second',
          () => tracks.last.subtitle == second.subtitle,
        );
        expect(tracks.last.subtitleFingerprint, first.subtitleFingerprint);
        for (var i = 0; i < 6; i++) {
          final next = tracks.last.subtitle! + 1;
          cues.attachSubtitle(file('Extra $i'), expected: tracks.last);
          await wait('bounded attachment', () => tracks.last.subtitle == next);
        }
        final full = tracks.last;
        expect(
          () => cues.attachSubtitle(file('Overflow'), expected: full),
          throwsA(SubtitleLoadFailure.limit),
        );
        expect(timing.subtitleOffset(expected: full), Duration.zero);
        cues.attachSubtitle(long, expected: full);
        await wait(
          'reuse when full',
          () => tracks.last.subtitle == first.subtitle,
        );
        expect(tracks.last.capabilities.subtitles, full.capabilities.subtitles);
      },
    );
  }

  Future<void> probe(String name, String requirement) async {
    final executable = '${fixture.directory.path}/$name-probe';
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
      '-UNDEBUG',
      'test/${name}_probe.c',
      '-lmpv',
      '-lm',
      '-lpthread',
      '-o',
      executable,
    ]);
    expect(
      built.exitCode,
      0,
      reason: 'Compile the isolated libmpv $name probe',
    );
    final measured = await Process.run(
      executable,
      const [],
      workingDirectory: fixture.directory.path,
    );
    expect(measured.exitCode, 0, reason: requirement);
  }

  test(
    'decoded audio changes from 330 to 660 Hz and back on one player',
    () =>
        probe('tone', 'Require three sustained frequencies on advancing media'),
  );

  test(
    'stop services pending video updates before detaching the renderer',
    () => probe('stop', 'Require bounded draining and unconditional teardown'),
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

  for (final attached in [false, true]) {
    test(
      'earlier, later and reset move visible ${attached ? "attached" : "embedded"} cues on uninterrupted video',
      () async {
        final player = createMpvPlayer(fixture.policy, silent: true);
        addTearDown(player.dispose);
        final timing = player as SubtitleTiming;
        final events = <PlayerEvent>[];
        final history = player.events.listen(events.add);
        addTearDown(history.cancel);
        final positions = events.whereType<PositionChanged>();
        final samples = <({int quarter, bool visible, int motion})>[];
        final pictures = framesFor(player).listen((frame) {
          if (frame == null) return;
          final sample = _sample(frame);
          samples.add((
            quarter: _quarter(frame),
            visible: sample.cueWidth > 0,
            motion: sample.motion,
          ));
        });
        addTearDown(pictures.cancel);

        final initial = player.events.firstWhere(
          (event) => event is TracksChanged,
        );
        final generation = await player.open(
          MediaKind.onDemand,
          fixture.source('/timed.mp4', StreamFormat.mp4),
        );
        final original = await initial as TracksChanged;
        final selected = player.events
            .where(
              (e) => e is TracksChanged && e.subtitle == (attached ? 3 : 1),
            )
            .first;
        if (attached) {
          final document = SubtitleDocument.subRip(
            utf8.encode(
              [
                for (final second in [2, 5, 8])
                  '$second\n00:00:0$second,000 --> 00:00:0${second + 1},000\nExternal\n',
              ].join('\n'),
            ),
          );
          (player as SubtitleAttachment).attachSubtitle(
            document,
            expected: original,
          );
        } else {
          player.select(TrackKind.subtitle, 1);
        }
        final snapshot = await selected as TracksChanged;
        final clock = Stopwatch()..start();

        // Source cues span [2,3), [5,6), [8,9). Check the middle of both
        // the shifted window and the original window on distinct moving frames.
        Future<void> check(int second, bool visible) async {
          // Position events are sampled less often than pictures and can
          // arrive ahead of or behind a batch of frames under load. Wait for
          // both to cross the boundary, then use the picture's own time.
          final start = second * 4 + 1;
          final end = start + 2;
          while (positions.isEmpty ||
              positions.last.position.inMilliseconds < end * 250 ||
              samples.isEmpty ||
              samples.last.quarter < end) {
            if (clock.elapsed > const Duration(seconds: 13) ||
                events.whereType<PlaybackFailed>().isNotEmpty) {
              fail('Playback interrupted before second $second');
            }
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
          final window = samples.where(
            (s) => s.quarter >= start && s.quarter < end,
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

        timing.setSubtitleOffset(
          const Duration(seconds: -1),
          expected: snapshot,
        );
        await check(1, true);
        await check(2, false);
        timing.setSubtitleOffset(
          const Duration(seconds: 1),
          expected: snapshot,
        );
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
  }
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

  Future<void> extend() async {
    final extended = await Process.run('ffmpeg', [
      '-y',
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
  }

  for (final cancel in [false, true]) {
    test(
      'paused embedded selection while a range is held keeps the pump responsive, cancel=$cancel',
      () async {
        await extend();
        final player = createMpvPlayer(fixture.policy, silent: true);
        addTearDown(player.dispose);
        final waiting = Completer<void>(), release = Completer<void>();
        addTearDown(() {
          fixture.beforeExtendedRange = null;
          if (!release.isCompleted) release.complete();
        });
        final events = <PlayerEvent>[];
        final watch = player.events.listen(events.add);
        addTearDown(watch.cancel);
        final generation = await player.open(
          MediaKind.onDemand,
          fixture.source('/extended.mp4', StreamFormat.mp4),
        );
        final paused = player.events.firstWhere(
          (event) =>
              event is PhaseChanged && event.phase == PlaybackPhase.paused,
        );
        player.pause(true);
        await paused.timeout(const Duration(seconds: 4));
        fixture.beforeExtendedRange = () {
          if (!waiting.isCompleted) waiting.complete();
          return release.future;
        };
        player.seek(const Duration(seconds: 37));
        await waiting.future.timeout(const Duration(seconds: 5));
        final before = events.whereType<TracksChanged>().last;
        player.select(TrackKind.subtitle, 1, expected: before);
        // A pending command must retire the old snapshot synchronously.
        expect(
          () => player.select(TrackKind.subtitle, 2, expected: before),
          throwsA(PlayerFailure.cancelled),
        );
        player.pause(false);
        // This timer cannot run when a synchronous sid change is waiting on
        // the same isolate that supplies its packets.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (cancel) {
          player.stop();
          release.complete();
          await Future<void>.delayed(Duration.zero);
          expect(
            events.whereType<PhaseChanged>().last.phase,
            PlaybackPhase.stopped,
          );
          expect(events.whereType<PlaybackFailed>(), isEmpty);
          return;
        }
        release.complete();
        final deadline = Stopwatch()..start();
        while (deadline.elapsed < const Duration(seconds: 5)) {
          if (events.whereType<TracksChanged>().last.subtitle == 1 &&
              events.whereType<PhaseChanged>().last.phase ==
                  PlaybackPhase.playing)
            break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final after = events.whereType<TracksChanged>().last;
        expect(after.generation, generation);
        expect(after.subtitle, 1);
        expect(after.subtitleSwitchFailure, isNull);
        expect(
          events.whereType<PhaseChanged>().last.phase,
          PlaybackPhase.playing,
        );
        expect(events.whereType<PlaybackFailed>(), isEmpty);
      },
    );
  }

  for (final attached in [false, true]) {
    test(
      'a changed strong validator on a direct same-length range retires ${attached ? "attached" : "embedded"} timing bindings',
      () async {
        fixture.rangeTag = '"initial"';
        fixture.observedRanges.clear();
        await extend();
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

        // The throttled range can start buffering again after open. A track
        // reply alone does not mean the player can accept an attachment.
        final playing = Completer<TracksChanged>();
        final loaded = Completer<TracksChanged>();
        if (attached) {
          PlaybackPhase? phase;
          TracksChanged? selected;
          final watch = player.events.listen((event) {
            if (event is PhaseChanged) phase = event.phase;
            if (event is TracksChanged) {
              selected = event;
              if (event.subtitle == 3 && !loaded.isCompleted) {
                loaded.complete(event);
              }
            }
            if (event is PositionChanged &&
                phase == PlaybackPhase.playing &&
                selected?.subtitle == 2 &&
                !playing.isCompleted) {
              playing.complete(selected!);
            }
          });
          addTearDown(watch.cancel);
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

        TracksChanged? external;
        if (attached) {
          expect(
            await playing.future.timeout(const Duration(seconds: 4)),
            same(held),
          );
          (player as SubtitleAttachment).attachSubtitle(
            SubtitleDocument.subRip(
              Uint8List.fromList(
                utf8.encode('1\n00:00:00,000 --> 00:00:48,000\nExternal\n'),
              ),
            ),
            expected: held,
          );
          external = await loaded.future.timeout(const Duration(seconds: 4));
          expect(external.subtitleFingerprint, isNotNull);
          timing.setSubtitleOffset(
            const Duration(seconds: 2),
            expected: external,
          );
        }
        fixture.rangeTag = '"replacement"';
        final changed = tracks.firstWhere(
          (event) =>
              event.subtitle == (attached ? null : 2) &&
              event.subtitleFingerprint == null,
        );
        player.seek(const Duration(seconds: 37));
        final current = await changed.timeout(const Duration(seconds: 8));
        expect(fixture.observedRanges, contains(fixture.rangeTag));
        expect(current.videoFingerprint, isNull);
        expect(current.attachedSubtitles, isEmpty);
        expect(current.generation, generation);
        expect(
          () => timing.setSubtitleOffset(Duration.zero, expected: held),
          throwsA(PlayerFailure.cancelled),
        );
        if (external != null) {
          expect(current.capabilities.subtitles, [1, 2]);
          expect(
            () => player.select(TrackKind.subtitle, 3, expected: external),
            throwsA(PlayerFailure.cancelled),
          );
          expect(
            () => player.select(TrackKind.subtitle, 3),
            throwsA(PlayerFailure.unsupported),
          );
          final embedded = await select(2);
          expect(timing.subtitleOffset(expected: embedded), Duration.zero);
        } else {
          expect(timing.subtitleOffset(expected: current), Duration.zero);
        }
        final other = await select(1);
        expect(other.subtitleFingerprint, isNull);
        expect(timing.subtitleOffset(expected: other), Duration.zero);
      },
    );
  }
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
