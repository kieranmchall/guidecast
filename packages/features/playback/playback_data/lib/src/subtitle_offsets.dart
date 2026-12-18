part of '../playback_data.dart';

/// One on-demand tune. The driver owns in-session timing. Only an observed
/// embedded selection with an exact file fingerprint may cross tune boundaries.
final class _Corrections {
  _Corrections(this._db, this._item);
  final LocalDatabase _db;
  final OnDemandTarget _item;
  SubtitleKey? _key;
  TimingProblem? problem;

  void observe(TracksChanged event, SubtitleTiming player) {
    final fingerprint = event.subtitleFingerprint;
    if (fingerprint == null ||
        event.subtitle == null ||
        !event.capabilities.subtitles.contains(event.subtitle)) {
      _key = null;
      problem = null;
      return;
    }
    // An audio or capability update can republish the same subtitle.
    // Do not undo a locally applied correction after a failed save.
    if (_key?.fingerprint == fingerprint &&
        problem != TimingProblem.stale &&
        problem != TimingProblem.inactive)
      return;
    _key = null;
    problem = null;
    Duration? saved;
    try {
      final key = _key = (
        item: _item.episode == null
            ? ProgressKey.movie(_item.providerId)
            : ProgressKey.episode(_item.providerId, _item.streamId),
        fingerprint: fingerprint,
      );
      saved = _db.subtitleOffsets.read(key);
    } catch (error) {
      problem = _storageProblem(error, writing: false);
      return;
    }
    if (saved == null) {
      problem = TimingProblem.denied;
      return;
    }
    try {
      if (player.subtitleOffset(expected: event) != saved) {
        player.setSubtitleOffset(saved, expected: event);
      }
    } on PlayerFailure catch (error) {
      problem = error == PlayerFailure.cancelled
          ? TimingProblem.stale
          : TimingProblem.inactive;
    } on SubtitleTimingFailure {
      problem = TimingProblem.restore;
    } catch (_) {
      problem = TimingProblem.unknown;
    }
  }

  void save(Duration applied) {
    problem = null;
    final key = _key;
    if (key == null) return;
    try {
      if (!_db.subtitleOffsets.save(key, applied))
        problem = TimingProblem.denied;
    } catch (error) {
      // The driver has already accepted the change. Never claim durable
      // success and never interrupt a picture to undo a local correction.
      problem = _storageProblem(error, writing: true);
    }
  }

  TimingProblem _storageProblem(Object error, {required bool writing}) {
    final (read, save) = switch (error) {
      DatabaseFailure.invalid => (
        TimingProblem.readInvalid,
        TimingProblem.saveInvalid,
      ),
      DatabaseFailure.busy => (TimingProblem.readBusy, TimingProblem.saveBusy),
      DatabaseFailure.closed => (
        TimingProblem.readClosed,
        TimingProblem.saveClosed,
      ),
      DatabaseFailure.finished => (
        TimingProblem.readFinished,
        TimingProblem.saveFinished,
      ),
      DatabaseFailure.storage => (
        TimingProblem.readStorage,
        TimingProblem.saveStorage,
      ),
      DatabaseFailure.migration => (
        TimingProblem.readMigration,
        TimingProblem.saveMigration,
      ),
      _ => (TimingProblem.readUnknown, TimingProblem.saveUnknown),
    };
    return writing ? save : read;
  }
}
