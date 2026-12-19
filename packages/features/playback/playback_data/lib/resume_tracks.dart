part of 'playback_data.dart';

/// An engine ID belongs to a single snapshot. Prefer an order-independent
/// fingerprint. For indistinguishable copies, require the same multiplicity
/// and ID so removing one cannot silently select its neighbour.
Map<PlaybackTrack, String> _resumeKeys(_TrackBinding binding) {
  final event = binding.event;
  final keys = <PlaybackTrack, String>{};
  for (final subtitles in [false, true]) {
    final ids = subtitles
        ? event.capabilities.subtitles
        : event.capabilities.audio;
    final identities = subtitles
        ? event.subtitleIdentities
        : event.audioIdentities;
    final languages = subtitles
        ? event.subtitleLanguages
        : event.audioLanguages;
    final fingerprints = <int, int>{};
    final counts = <int, int>{};
    for (final id in ids) {
      final key = identities[id] ?? _languageKey(languages[id]);
      fingerprints[id] = key;
      counts[key] = (counts[key] ?? 0) + 1;
    }
    for (final entry in binding._ids.entries) {
      if (entry.key.subtitle != subtitles) continue;
      final id = entry.value;
      if (id == null) {
        keys[entry.key] = 'off';
        continue;
      }
      final key = fingerprints[id]!;
      final count = counts[key]!;
      keys[entry.key] = count == 1 ? '$key' : '$key:$count:$id';
    }
  }
  return keys;
}

// Adapters without metadata can still use the fixed language vocabulary.
// Reserve negative values for this fallback, independent of enum ordering.
int _languageKey(TrackLanguage? language) {
  var key = 0;
  for (final unit in (language?.name ?? '').codeUnits) {
    key = (key * 31 + unit).toUnsigned(31);
  }
  return -key - 1;
}

/// One tune only. Defaults, unavailable tracks and automatic fallback never
/// overwrite a viewer's explicit choice. The picker always uses engine events.
final class _ResumeSelections {
  _ResumeSelections(this.history, this._report) : _saved = history.tracks {
    if (history.resume != null) {
      if (_saved.audio case final key?) _restore[false] = key;
      if (_saved.subtitle case final key?) _restore[true] = key;
    }
  }

  final PlaybackHistory history;
  final void Function() _report;
  final _failures = <bool, TrackResult>{};
  TrackRestoreFailures? get failures => _failures.isEmpty
      ? null
      : (audio: _failures[false], subtitle: _failures[true]);
  ResumeTracks _saved;
  final _restore = <bool, String>{};
  final _pending = <bool, String>{};

  void requested(_TrackBinding tracks, PlaybackTrack choice) {
    _restore.remove(choice.subtitle);
    _pending[choice.subtitle] = tracks._resumeKeysByChoice[choice]!;
    // An explicit selection of the current track (including Off) may
    // produce no new event. Its actual state is already confirmed.
    if (choice.selected) {
      final previous = failures;
      _confirm(tracks);
      if (failures != previous) _report();
    }
  }

  void _confirm(_TrackBinding tracks) {
    if (_pending.isEmpty) return;
    for (final choice in tracks.choices.where((choice) => choice.selected)) {
      final key = _pending[choice.subtitle];
      if (key == null || tracks._resumeKeysByChoice[choice]! != key) continue;
      _pending.remove(choice.subtitle);
      _failures.remove(choice.subtitle);
      _saved = choice.subtitle
          ? (audio: _saved.audio, subtitle: key)
          : (audio: key, subtitle: _saved.subtitle);
      history.rememberTracks(_saved);
    }
  }

  void update(PlayerEngine engine, _TrackBinding? tracks) {
    if (tracks == null) return;
    _confirm(tracks);
    if (_restore.isEmpty || !tracks.active()) return;
    for (final choice in tracks.choices) {
      final key = _restore[choice.subtitle];
      if (key == null || key != tracks._resumeKeysByChoice[choice]!) continue;
      // The first command may synchronously replace the snapshot. In
      // that case let its fresh event resolve the second choice.
      if (!choice.selected) {
        final result = tracks.send(engine, choice);
        if (result == TrackResult.cancelled) continue;
        if (result != TrackResult.accepted) _failures[choice.subtitle] = result;
      }
      _restore.remove(choice.subtitle);
    }
  }
}
