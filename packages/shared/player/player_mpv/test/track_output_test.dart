import 'dart:io';

import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/src/engine.dart' show Frame, framesFor;
import 'package:test/test.dart';

import 'fixtures.dart';

/// A moving upper half and black lower half distinguish a real subtitle from
/// bright source pixels, and a changing image from a frozen caption overlay.
Future<void> _card(Directory directory) async {
  String stamp(int n) => '00:00:${n.toString().padLeft(2, '0')},000';
  await File('${directory.path}/repeated.srt').writeAsString(
    [
      for (var i = 0; i < 12; i++)
        '${i + 1}\n${stamp(i)} --> ${stamp(i + 1)}\nCAPTION TEST\n',
    ].join('\n'),
  );
  final generated = await Process.run('ffmpeg', [
    '-loglevel',
    'error',
    '-i',
    'movie.mp4',
    '-i',
    'repeated.srt',
    '-map',
    '0:v',
    '-map',
    '0:a',
    '-map',
    '1:s',
    '-vf',
    'drawbox=x=0:y=ih/2:w=iw:h=ih/2:color=black:t=fill',
    '-c:v',
    'mpeg4',
    '-c:a',
    'copy',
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
  await File('${directory.path}/track-card.mp4')
      .rename('${directory.path}/movie.mp4');
}

({int motion, bool cue}) _sample(Frame frame) {
  final pixels = frame.rgba!;
  final middle = pixels.length ~/ 2;
  var motion = 0, white = 0;
  for (var i = 0; i < middle; i += 32) {
    motion = ((motion * 31) ^ pixels[i]).toUnsigned(31);
  }
  for (var i = middle; i < pixels.length; i += 4) {
    if (pixels[i] > 180 && pixels[i + 1] > 180 && pixels[i + 2] > 180) white++;
  }
  return (motion: motion, cue: white >= 16);
}

void main() {
  final fixture = Fixtures();
  setUpAll(() async {
    await fixture.start();
    await _card(fixture.directory);
  });
  tearDownAll(fixture.close);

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

  test('moving picture and subtitles off, on, off across audio switches keep the same tune', () async {
    final player = createMpvPlayer(fixture.policy, silent: true);
    addTearDown(player.dispose);
    final events = <PlayerEvent>[];
    final history = player.events.listen(events.add);
    addTearDown(history.cancel);
    final motion = <int>{};
    var caption = false;
    final pictures = framesFor(player).listen((frame) {
      if (frame == null) return;
      final sample = _sample(frame);
      if (sample.cue == caption) {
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
      caption = subtitle != null;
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
}
