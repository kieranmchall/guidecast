import 'package:flutter_test/flutter_test.dart';
import 'package:player_core/player_core.dart';

import 'library_scale_continuity.dart';

void main() {
  const caps = (
    seek: false,
    hardwareDecoding: false,
    audio: [1],
    subtitles: <int>[],
  );
  const selected = TracksChanged(1, caps, 1, null);
  const playing = PhaseChanged(1, PlaybackPhase.playing);
  const ticks = [250000, 750000, 1250000, 1750000, 2250000, 2750000];
  Continuity sample({
    List<int> frames = ticks,
    List<int> positions = ticks,
    List<PlayerEvent> interruptions = const [],
    bool initialAudio = true,
  }) {
    final events = <ObservedEvent>[
      (at: -3, event: playing),
      if (initialAudio) (at: -2, event: selected),
      (at: -1, event: const PositionChanged(1, Duration.zero)),
      for (final t in positions)
        (at: t, event: PositionChanged(1, Duration(microseconds: t))),
      for (var i = 0; i < interruptions.length; i++)
        (at: 1000000 + i, event: interruptions[i]),
    ]..sort((a, b) => a.at.compareTo(b.at));
    return Continuity(events, frames, 0, 2000000, 3000000);
  }

  test(
    'healthy playback spans publication with leading and trailing samples',
    () {
      final evidence = sample();
      expect(evidence.ok, isTrue);
      expect(evidence.positions.leading, 250000);
      expect(evidence.pictures.trailing, 250000);
      expect(evidence.pictures.largest, 500000);
    },
  );
  test('rejects initial or transient loss of selected audio and phase', () {
    expect(sample(initialAudio: false).ok, isFalse);
    expect(
      sample(
        interruptions: [const TracksChanged(1, caps, null, null), selected],
      ).ok,
      isFalse,
    );
    for (final phase in PlaybackPhase.values.where(
      (p) => p != PlaybackPhase.playing,
    )) {
      expect(
        sample(interruptions: [PhaseChanged(1, phase), playing]).ok,
        isFalse,
      );
    }
    expect(
      sample(interruptions: [const PhaseChanged(2, PlaybackPhase.playing)]).ok,
      isFalse,
    );
    expect(
      sample(interruptions: [const PlaybackFailed(1, PlayerFailure.transport)])
          .ok,
      isFalse,
    );
  });
  test(
    'rejects early stop, gaps and progress outside the refresh interval',
    () {
      for (final samples in [
        ticks.take(2).toList(),
        ticks.skip(2).toList(),
        ticks.take(4).toList(),
        [250000, 750000, 2250000, 2750000],
        [2250000, 2750000],
      ]) {
        expect(sample(frames: samples).ok, isFalse);
        expect(sample(positions: samples).ok, isFalse);
      }
      expect(
        sample(interruptions: [const PositionChanged(1, Duration.zero)]).ok,
        isFalse,
      );
    },
  );
}
