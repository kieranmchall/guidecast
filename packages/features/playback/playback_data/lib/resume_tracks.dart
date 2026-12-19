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
      if (subtitles && event.attachedSubtitles.containsKey(id)) continue;
      final key = identities[id] ?? _languageKey(languages[id]);
      fingerprints[id] = key;
      counts[key] = (counts[key] ?? 0) + 1;
    }
    for (final entry in binding._ids.entries) {
      if (entry.key.subtitle != subtitles) continue;
      final id = entry.value;
      if (id == null) {
        // Match Off across submission and readback only for the same video.
        // This scoped key is never copied into the per-item checkpoint.
        keys[entry.key] = binding.exactSubtitles
            ? 'off:${event.videoFingerprint}'
            : 'off';
        continue;
      }
      final key = fingerprints[id];
      if (key == null) continue;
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

  // A file matches only by its digest, never by a tune-local number or
  // embedded metadata. Only the video-specific store can restore it.
  String? _external;
  bool awaitingSubtitle = false;
  void preferSavedSubtitle() => _restore.remove(true);

  void attached(_TrackBinding tracks, String digest) {
    awaitingSubtitle = false;
    preferSavedSubtitle();
    _pending.remove(true);
    _external = digest;
    final event = tracks.event;
    if (event.attachedSubtitles[event.subtitle] == digest &&
        event.subtitleSwitchFailure == null) {
      _confirm(tracks, true, report: true);
    }
  }

  void requested(_TrackBinding tracks, PlaybackTrack choice) {
    final subtitle = choice.subtitle;
    _restore.remove(subtitle);
    if (subtitle) {
      awaitingSubtitle = false;
      final digest = tracks.event.attachedSubtitles[tracks._ids[choice]];
      if (digest != null) return attached(tracks, digest);
      _external = null;
    }
    _pending[subtitle] = tracks._resumeKeysByChoice[choice]!;
    // Re-selecting the current track or Off may produce no new event.
    if (choice.selected && (!subtitle || tracks.problem == null)) {
      _confirm(tracks, subtitle, report: true);
    }
  }

  void observe(_TrackBinding tracks) {
    if (tracks.restoreReply) {
      awaitingSubtitle = false;
      if (tracks.problem case final failure?) _failures[true] = failure;
    }
    _confirm(tracks, false);
    _confirm(tracks, true);
  }

  void _confirm(_TrackBinding tracks, bool subtitle, {bool report = false}) {
    // Consume a subtitle request on the first reply, including rejection.
    // A later automatic change cannot confirm an earlier failed command.
    final external = subtitle ? _external : null;
    if (subtitle) _external = null;
    final key = subtitle ? _pending.remove(true) : _pending[false];
    if (key == null && external == null) return;
    final event = tracks.event;
    if (subtitle && (!event.subtitleKnown || tracks.problem != null)) return;
    final selected = tracks.choices
        .where((t) => t.selected && t.subtitle == subtitle)
        .firstOrNull;
    if (selected == null) return;
    if (external != null) {
      if (event.attachedSubtitles[event.subtitle] != external) return;
    } else if (tracks._resumeKeysByChoice[selected] != key) {
      return;
    }
    _pending.remove(subtitle);
    // Explicit Off belongs to the exact file when the store is available.
    // Clear any previous embedded choice without applying Off to a remake.
    final scopedOff = tracks.exactSubtitles && event.subtitle == null;
    _saved = subtitle
        ? (audio: _saved.audio, subtitle: scopedOff ? null : key)
        : (audio: key, subtitle: _saved.subtitle);
    final cleared = _failures.remove(subtitle) != null;
    history.rememberTracks(_saved);
    if (report && cleared) _report();
  }

  _TrackBinding? _lastRestore;
  void update(PlayerEngine engine, _TrackBinding tracks) {
    if (_restore.isEmpty || !tracks.active() || identical(_lastRestore, tracks))
      return;
    _lastRestore = tracks;
    for (final choice in tracks.choices) {
      if (choice.subtitle && !tracks.event.subtitleKnown) continue;
      final key = _restore[choice.subtitle];
      if (key == null || key != tracks._resumeKeysByChoice[choice]) continue;
      // The first command may synchronously replace the snapshot. In
      // that case let its fresh event resolve the second choice.
      if (!choice.selected) {
        final result = tracks.send(engine, choice);
        if (result == TrackResult.cancelled) continue;
        // The native driver drains an embedded switch before publishing its
        // next track snapshot. Immediate submission failures are echoed there.
        if (choice.subtitle && tracks._ids[choice] != null) {
          awaitingSubtitle =
              result == TrackResult.accepted ||
              result == TrackResult.subtitleSubmission;
        }
        if (result != TrackResult.accepted) _failures[choice.subtitle] = result;
      }
      _restore.remove(choice.subtitle);
    }
  }
}
