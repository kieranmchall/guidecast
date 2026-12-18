part of '../playback_data.dart';

ProgressKey _progressKey(OnDemandTarget item) => item.episode == null
    ? ProgressKey.movie(item.providerId)
    : ProgressKey.episode(item.providerId, item.streamId);

/// A request must match the actual selected track before it can replace a
/// preference. Keep only the pending intent and the video's opaque identity.
typedef _Request = ({SubtitleKey key, int? id, String? digest, bool explicit});

final class _SavedSubtitles {
  _SavedSubtitles(this._db, this._item, this._resolve, this._report);
  final LocalDatabase _db;
  final OnDemandTarget _item;
  final List<int>? Function(String) _resolve;
  final void Function() _report;
  bool _attempted = false;
  int revision = 0;
  _Request? _pending;
  SubtitleSearchProblem? problem;

  SubtitleKey _key(String video) =>
      (item: _progressKey(_item), fingerprint: video);

  /// Only called after a user's command was accepted. A re-selection can
  /// leave the native snapshot unchanged and produce no further event.
  void selected(_TrackBinding binding, {int? id, String? digest}) {
    _attempted = true;
    revision++;
    _pending = null;
    final event = binding.event;
    final video = event.videoFingerprint;
    if (video == null) return;
    final pending = _pending = (
      key: _key(video),
      id: id,
      digest: digest,
      explicit: true,
    );
    if (event.subtitleSwitchFailure == null && _matches(event, pending)) {
      observe(event, binding.allowed);
      _report();
    }
  }

  bool _matches(TracksChanged event, _Request request) {
    final active = event.subtitle;
    if (!event.subtitleKnown ||
        request.key.fingerprint != event.videoFingerprint)
      return false;
    if (active != null && !event.capabilities.subtitles.contains(active))
      return false;
    if (request.digest != null) {
      return active != null &&
          event.attachedSubtitles[active] == request.digest;
    }
    return request.id == active && !event.attachedSubtitles.containsKey(active);
  }

  void observe(TracksChanged event, bool Function() permitted) {
    final request = _pending;
    if (request == null) return;
    _pending = null;
    // A rejected native command never establishes a deliberate choice,
    // even if another actor happened to select the same numeric ID.
    if (event.subtitleSwitchFailure != null) return;
    if (!_matches(event, request)) {
      problem = SubtitleSearchProblem.fileUnconfirmed;
      return;
    }
    problem = null;
    if (!request.explicit) return;
    final digest = request.digest;
    final choice = digest != null
        ? SubtitleChoice.file(digest)
        : request.id == null
        ? const SubtitleChoice.off()
        : const SubtitleChoice.none();
    try {
      if (!permitted() || !_db.subtitleChoices.save(request.key, choice)) {
        problem = SubtitleSearchProblem.saveChoiceDenied;
      }
    } catch (error) {
      problem = _failure(error, writing: true);
    }
  }

  /// One lookup per tune, after resume, with an authoritative track snapshot.
  /// Never retry on a later position update or an automatic track change.
  void restore(XtreamOnDemandSession session, _TrackBinding binding) {
    final event = binding.event;
    final video = event.videoFingerprint;
    if (_attempted ||
        video == null ||
        !event.subtitleKnown ||
        (event.subtitle != null &&
            !event.capabilities.subtitles.contains(event.subtitle)))
      return;
    _attempted = true;
    final key = _key(video);
    final start = revision;
    void validate() {
      if (start != revision ||
          !identical(binding, session._tracks) ||
          !binding.active()) {
        throw SubtitleSearchProblem.fileStale;
      }
      if (!session.canSearchSubtitles(event.generation)) {
        throw SubtitleSearchProblem.selectionDenied;
      }
    }

    try {
      validate();
      final SubtitleChoice? choice;
      try {
        choice = _db.subtitleChoices.read(key);
      } catch (error) {
        throw _failure(error, writing: false);
      }
      if (choice == null) throw SubtitleSearchProblem.readChoiceDenied;
      if (!choice.selected) return;
      validate();
      final digest = choice.digest;
      if (digest == null) {
        if (event.subtitle == null) return;
        session._engine.select(TrackKind.subtitle, null, expected: event);
      } else {
        _attachPrepared(
          session._engine,
          () => _resolve(digest),
          validate,
          expected: event,
          identify: true,
          expectedDigest: digest,
        );
      }
      final request = (key: key, id: null, digest: digest, explicit: false);
      if (!_matches(event, request)) _pending = request;
    } on SubtitleSearchProblem catch (error) {
      if (start == revision) problem = error;
    } on PlayerFailure catch (error) {
      problem = switch (error) {
        PlayerFailure.subtitleOff => SubtitleSearchProblem.restoreOff,
        PlayerFailure.subtitleOffUnconfirmed =>
          SubtitleSearchProblem.restoreOffUnconfirmed,
        PlayerFailure.cancelled => SubtitleSearchProblem.fileStale,
        _ => SubtitleSearchProblem.fileSelection,
      };
    } on SubtitleTimingFailure {
      problem = SubtitleSearchProblem.fileDelay;
    } catch (_) {
      problem = SubtitleSearchProblem.fileUnknown;
    }
  }

  SubtitleSearchProblem _failure(Object error, {required bool writing}) {
    final (read, save) = switch (error) {
      DatabaseFailure.invalid => (
        SubtitleSearchProblem.readChoiceInvalid,
        SubtitleSearchProblem.saveChoiceInvalid,
      ),
      DatabaseFailure.busy => (
        SubtitleSearchProblem.readChoiceBusy,
        SubtitleSearchProblem.saveChoiceBusy,
      ),
      DatabaseFailure.closed => (
        SubtitleSearchProblem.readChoiceClosed,
        SubtitleSearchProblem.saveChoiceClosed,
      ),
      DatabaseFailure.finished => (
        SubtitleSearchProblem.readChoiceFinished,
        SubtitleSearchProblem.saveChoiceFinished,
      ),
      DatabaseFailure.storage => (
        SubtitleSearchProblem.readChoiceStorage,
        SubtitleSearchProblem.saveChoiceStorage,
      ),
      DatabaseFailure.migration => (
        SubtitleSearchProblem.readChoiceMigration,
        SubtitleSearchProblem.saveChoiceMigration,
      ),
      _ => (
        SubtitleSearchProblem.readChoiceUnknown,
        SubtitleSearchProblem.saveChoiceUnknown,
      ),
    };
    return writing ? save : read;
  }
}
