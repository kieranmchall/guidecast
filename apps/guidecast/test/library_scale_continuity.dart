import 'package:player_core/player_core.dart';

typedef ObservedEvent = ({int at, PlayerEvent event});

bool previewReady(Iterable<ObservedEvent> events) {
  final values = events.map((v) => v.event);
  final tracks = values.whereType<TracksChanged>().lastOrNull;
  return values.whereType<PhaseChanged>().lastOrNull?.phase ==
          PlaybackPhase.playing &&
      tracks != null &&
      tracks.audio != null &&
      tracks.capabilities.audio.contains(tracks.audio) &&
      values.whereType<PositionChanged>().isNotEmpty;
}

/// One second without a new raster or advancing position is a failed
/// continuity check. Report all gaps, including the edges of the window.
final class SampleGaps {
  SampleGaps(List<int> samples, int start, int finish, int end) {
    count = samples.length;
    leading = (samples.firstOrNull ?? end) - start;
    trailing = end - (samples.lastOrNull ?? start);
    largest = leading > trailing ? leading : trailing;
    for (var i = 1; i < count; i++) {
      final gap = samples[i] - samples[i - 1];
      if (gap > largest) largest = gap;
    }
    ok =
        largest <= Duration.microsecondsPerSecond &&
        samples.where((s) => s <= finish).length >= 2 &&
        samples.any((s) => s > finish);
  }
  late final int count, leading, trailing;
  late int largest;
  late final bool ok;
}

final class Continuity {
  Continuity(
    List<ObservedEvent> events,
    List<int> rasters,
    int start,
    int finish,
    int end,
  ) {
    final prior = events.where((e) => e.at < start);
    final during = events.where((e) => e.at >= start && e.at <= end);
    generations = events.map((e) => e.event.generation).toSet().length;
    final phases = during.map((v) => v.event).whereType<PhaseChanged>();
    phaseChanges = phases.length;
    audio = during
        .map((v) => v.event)
        .whereType<TracksChanged>()
        .every(
          (t) => t.audio != null && t.capabilities.audio.contains(t.audio),
        );
    final initial =
        prior
            .map((v) => v.event)
            .whereType<PositionChanged>()
            .lastOrNull
            ?.position ??
        Duration.zero;
    var previous = initial;
    final advancing = <int>[];
    var reversed = false;
    for (final point in during) {
      if (point.event case PositionChanged(:final position)) {
        if (position < previous) reversed = true;
        if (position > previous) advancing.add(point.at);
        previous = position;
      }
    }
    progress = (previous - initial).inMilliseconds;
    positions = SampleGaps(advancing, start, finish, end);
    pictures = SampleGaps(
      rasters.where((v) => v >= start && v <= end).toList(),
      start,
      finish,
      end,
    );
    ok =
        previewReady(prior) &&
        audio &&
        generations == 1 &&
        !reversed &&
        !events.any((e) => e.event is PlaybackFailed) &&
        phases.every((p) => p.phase == PlaybackPhase.playing) &&
        pictures.ok &&
        positions.ok;
  }
  late final SampleGaps positions, pictures;
  late final int progress, generations, phaseChanges;
  late final bool audio, ok;
}
