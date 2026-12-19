part of '../playback_data.dart';

ProgressKey _progressKey(OnDemandTarget item) => item.episode == null
    ? ProgressKey.movie(item.providerId)
    : ProgressKey.episode(item.providerId, item.streamId);

/// A request must match the actual selected track before it can replace a
/// preference. Only an opted-in transfer holds bytes until confirmation.
typedef _Request = ({
  SubtitleKey key,
  int? id,
  String? digest,
  bool explicit,
  _ReplayFile? download,
});

final class _SavedSubtitles {
  _SavedSubtitles(
    this._db,
    this._item,
    this._resolve,
    this._replay,
    this._report,
  );
  final LocalDatabase _db;
  final OnDemandTarget _item;
  final List<int>? Function(String)? _resolve;
  final SessionSubtitleDirectory? _replay;
  final void Function() _report;
  bool _attempted = false;
  bool _lookingUp = false;
  bool get restoring => _lookingUp || _pending?.explicit == false;
  int revision = 0;
  _Request? _pending;
  // At most eight external loads per tune. A listed track can be chosen
  // again after Off or replacement without reviving its old archive link.
  final _confirmed =
      <int, ({SubtitleKey key, String digest, _ReplayFile file})>{};
  SubtitleSearchProblem? problem;

  SubtitleKey _key(String video) =>
      (item: _progressKey(_item), fingerprint: video);

  void revokeDownload() {
    _confirmed.clear();
    if (_pending?.download != null) _pending = null;
  }

  /// Only called after a user's command was accepted. A re-selection can
  /// leave the native snapshot unchanged and produce no further event.
  void selected(
    _TrackBinding binding, {
    int? id,
    String? digest,
    _ReplayFile? download,
  }) {
    _attempted = true;
    _lookingUp = false;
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
      download: download,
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
          (request.id == null || request.id == active) &&
          event.attachedSubtitles[active] == request.digest;
    }
    return request.id == active && !event.attachedSubtitles.containsKey(active);
  }

  void observe(TracksChanged event, bool Function() permitted) {
    _confirmed.removeWhere(
      (id, track) =>
          track.key.fingerprint != event.videoFingerprint ||
          !event.capabilities.subtitles.contains(id) ||
          event.attachedSubtitles[id] != track.digest,
    );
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
    final replay = _replay;
    final file = request.download;
    final digest = request.digest;
    if (replay?._archive != null && digest != null) {
      if (file != null && event.subtitle != null) {
        // Both delivery and restoration supply the parser's immutable copy.
        if (_confirmed.length < 8 || _confirmed.containsKey(event.subtitle)) {
          _confirmed[event.subtitle!] = (
            key: request.key,
            digest: digest,
            file: file,
          );
        }
      } else if (request.explicit) {
        final track = _confirmed[request.id];
        if (track == null ||
            track.key != request.key ||
            track.digest != digest) {
          problem = SubtitleSearchProblem.fileMissing;
          return;
        }
        unawaited(_reselect(replay!, request, track.file, permitted));
        return;
      }
    }
    if (request.explicit) _save(request, file, permitted);
  }

  Future<void> _reselect(
    SessionSubtitleDirectory replay,
    _Request request,
    _ReplayFile file,
    bool Function() permitted,
  ) async {
    final start = revision;
    final session = replay._session;
    bool current() => start == revision && identical(session._saved, this);
    void validate() {
      if (!current() || !identical(_confirmed[request.id]?.file, file)) {
        throw SubtitleSearchProblem.fileStale;
      }
      if (!permitted()) throw SubtitleSearchProblem.selectionDenied;
      replay._check(file);
    }

    try {
      await replay._authorize(file, validate);
      validate();
      final tracks = session._tracks;
      if (tracks == null || !_matches(tracks.event, request)) {
        throw SubtitleSearchProblem.fileStale;
      }
      _save(request, file, permitted);
    } on SubtitleSearchProblem catch (error) {
      if (current()) problem = error;
    } catch (_) {
      if (current()) problem = SubtitleSearchProblem.fileUnknown;
    }
    if (current() && problem != null) _report();
  }

  void _save(
    _Request request,
    _ReplayFile? download,
    bool Function() permitted,
  ) {
    final digest = request.digest;
    try {
      final replay = _replay;
      if (download != null) replay?._check(download);
      if (!permitted()) throw SubtitleSearchProblem.saveChoiceDenied;
      final previous = replay?._archive == null
          ? null
          : _db.subtitleChoices.read(request.key);
      final choice = digest != null
          ? SubtitleChoice.file(
              digest,
              binding: download != null && replay?._archive != null
                  ? replay!._bind(download, digest)
                  : previous?.digest == digest
                  ? previous?.binding
                  : null,
            )
          : request.id == null
          ? const SubtitleChoice.off()
          : const SubtitleChoice.none();
      if (!_db.subtitleChoices.save(request.key, choice)) {
        problem = SubtitleSearchProblem.saveChoiceDenied;
      } else if (replay?._archive != null) {
        replay!._updateArchive(request.key, previous, choice, download);
      } else if (download != null && digest != null) {
        replay?._remember(request.key, digest, download);
      }
    } on SubtitleSearchProblem catch (error) {
      problem = error;
    } catch (error) {
      problem = _failure(error, writing: true);
    }
  }

  /// One lookup per tune, after resume, with an authoritative track snapshot.
  /// Never retry on a later position update or an automatic track change.
  Future<void> restore(
    XtreamOnDemandSession session,
    _TrackBinding binding,
  ) async {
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
    _ReplayFile? pending;
    var deferred = false;
    void validate() {
      if (start != revision ||
          !identical(binding, session._tracks) ||
          !binding.active()) {
        throw SubtitleSearchProblem.fileStale;
      }
      if (!session.canSearchSubtitles(event.generation)) {
        throw SubtitleSearchProblem.selectionDenied;
      }
      if (pending case final file?) _replay!._check(file);
    }

    try {
      validate();
      final choice = _readChoice(_db, key);
      if (choice == null) throw SubtitleSearchProblem.readChoiceDenied;
      if (!choice.selected) return;
      session._selections?.preferSavedSubtitle();
      validate();
      final digest = choice.digest;
      if (digest == null) {
        if (event.subtitle == null) return;
        session._engine.select(TrackKind.subtitle, null, expected: event);
      } else {
        final replay = _replay;
        final savedLink = choice.binding;
        final file = replay?._files[(key, digest)];
        if (replay != null && file != null) {
          _lookingUp = deferred = true;
          pending = file;
          await replay._authorize(file, validate);
        } else if (savedLink case final link?) {
          if (replay?._archive == null) throw SubtitleSearchProblem.fileMissing;
          _lookingUp = deferred = true;
          pending = await replay!._restoreArchive(key, digest, link, validate);
        } else if (replay?._archive != null) {
          throw SubtitleSearchProblem.fileMissing;
        }
        _attachPrepared(
          session._engine,
          () =>
              pending?.document ??
              _readSubtitle(
                () => _resolve?.call(digest),
                validate,
                restoring: true,
              ),
          () {
            validate();
            // Recheck after the asynchronous restore and immediately before
            // attachment, including any reentrant native digest callback.
            if (savedLink case final link?) {
              replay!._checkBinding(key, digest, link);
            }
          },
          expected: event,
          identify: true,
          expectedDigest: digest,
          verifyBytes: savedLink != null,
        );
      }
      final request = (
        key: key,
        id: null,
        digest: digest,
        explicit: false,
        download: pending,
      );
      if (!_matches(event, request)) _pending = request;
    } on SubtitleSearchProblem catch (error) {
      if (start == revision) problem = error;
    } on DatabaseFailure catch (error) {
      if (start == revision) problem = _failure(error, writing: false);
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
    } finally {
      _lookingUp = false;
      if (deferred &&
          start == revision &&
          problem != null &&
          identical(session._saved, this)) {
        _report();
      }
    }
  }

  // Map at the read boundary. The final binding check runs inside the
  // player's attachment callback, which treats untyped errors as file failures.
  static SubtitleChoice? _readChoice(LocalDatabase db, SubtitleKey key) {
    try {
      return db.subtitleChoices.read(key);
    } catch (error) {
      throw _failure(error, writing: false);
    }
  }

  static SubtitleSearchProblem _failure(Object error, {required bool writing}) {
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
