part of 'playback_application.dart';

/// A separate owner for every play, including restart of the very same item.
final class _SubtitlePlayback {
  _SubtitlePlayback(this.watch, this.item, this.allowed)
    : _session = watch.episodes.session;
  final int _session;
  final WatchOnDemand watch;
  final OnDemandTarget item;
  final bool Function() allowed;
  PlaybackInformation? _latest;
  SubtitleLookup? _lookup;
  Object? choice;

  void retire() {
    _lookup?.close();
    _lookup = null;
    choice = null;
    _latest = null;
  }

  void observe(OnDemandProgress progress) {
    final info = progress.information;
    if (info == null ||
        info.identity != item.identity ||
        (progress.phase != OnDemandPhase.playing &&
            progress.phase != OnDemandPhase.paused)) {
      retire();
      return;
    }
    if (_latest?.generation != info.generation) retire();
    _latest = info;
  }

  SubtitleLookup? open(PlaybackInformation info) {
    bool current() {
      try {
        final session = watch._session;
        // Only the owner may consult the player. Its access check reports
        // denial and releases this tune, so it must precede the local check.
        return watch._playback == this &&
            watch.episodes.session == _session &&
            _latest?.generation == info.generation &&
            info.identity == item.identity &&
            (session is! SubtitlePlaybackAccess ||
                (session as SubtitlePlaybackAccess).canSearchSubtitles(
                  info.generation,
                )) &&
            allowed();
      } catch (_) {
        return false;
      }
    }

    if (!identical(_latest, info) || !current()) return null;
    _lookup?.close();
    final row = item.episode;
    final media = row == null ? SubtitleMedia.movie : SubtitleMedia.episode;
    SubtitleMetadata? hints;
    try {
      hints = watch.subtitleMetadata?.call(item);
    } catch (_) {
      // Optional editorial metadata must never interrupt the current tune.
    }
    final year = switch (item.movieYear) {
      final int value when row == null && value >= 1000 && value <= 9999 =>
        value,
      _ => null,
    };
    final name = subtitleText(item.title);
    var title = subtitleSearchTitle(
      name,
      feedLabel: subtitleText(hints?.feedLabel),
    );
    if (hints != null &&
        (hints.media != media ||
            (row == null &&
                (hints.episodeId != null ||
                    hints.seriesId != null ||
                    hints.episodeTitle != null ||
                    hints.number != null)) ||
            (row != null &&
                (hints.movieId != null ||
                    (row.title.isNotEmpty &&
                        hints.episodeTitle != null &&
                        subtitleText(hints.episodeTitle).toLowerCase() !=
                            subtitleText(row.title).toLowerCase()))) ||
            (hints.year != null && (hints.year! < 1 || hints.year! > 9999)) ||
            (year != null && hints.year != null && hints.year != year) ||
            cleanSubtitleTitle(hints.title, feedLabel: hints.feedLabel) !=
                title.toLowerCase() ||
            (hints.number != null &&
                ((row?.season != null && row!.season != hints.number!.$1) ||
                    (row?.number != null &&
                        row!.number != hints.number!.$2))))) {
      hints = null;
      title = subtitleSearchTitle(name);
    }
    final season = row?.season ?? hints?.number?.$1;
    final episode = row?.number ?? hints?.number?.$2;
    final rate = info.fps ?? hints?.framesPerSecond;
    final initial = SubtitleMetadata(
      media,
      title,
      language: watch.preferredLanguage,
      year: row == null ? year ?? hints?.year : null,
      episodeTitle: row == null
          ? null
          : subtitleText(row.title.isEmpty ? hints?.episodeTitle : row.title),
      number: season == null || episode == null ? null : (season, episode),
      movieId: hints?.movieId,
      episodeId: hints?.episodeId,
      seriesId: hints?.seriesId,
      release: hints?.release,
      alternate: hints?.alternate,
      framesPerSecond: rate != null && rate.isFinite && rate > 0 ? rate : null,
    );
    return _lookup = SubtitleLookup._(
      initial,
      season,
      episode,
      watch.subtitles,
      current,
      watch.downloadSubtitle,
      item.selectionToken,
      info.generation,
      (file) {
        final receiver = watch.receiveSubtitle;
        if (receiver == null) throw SubtitleSearchProblem.noReceiver;
        final key = choice = Object();
        try {
          receiver(
            file,
            generation: info.generation,
            selection: item.selectionToken,
            current: () {
              if (choice != key) return false;
              if (current()) return true;
              choice = null;
              return false;
            },
          );
        } on SubtitleSearchProblem {
          choice = null;
          rethrow;
        } catch (_) {
          choice = null;
          throw SubtitleSearchProblem.transfer;
        }
      },
    );
  }
}

/// A presentation-safe summary. Only this exact offer can select the file.
final class SubtitleOffer {
  SubtitleOffer._(SubtitleMetadata file, this.review, this.position)
    : language = file.language.trim(),
      release = subtitleText(file.release),
      year = file.year,
      number = file.number,
      hearingImpaired = file.hearingImpaired,
      framesPerSecond = file.framesPerSecond;
  final int position;
  final int? year;
  final (int, int)? number;
  final String language, release;
  String? get frameRate {
    final fps = framesPerSecond;
    return fps != null && fps.isFinite && fps > 0 && fps < 1000
        ? fps.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '')
        : null;
  }

  final bool? hearingImpaired;
  final double? framesPerSecond;
  final SubtitleReview? review;
}

/// One open form. Edits, repeated searches and dismissal all retire the
/// previous request and its offers, independent of adapter cooperation.
final class SubtitleLookup {
  SubtitleLookup._(
    this.initial,
    this.season,
    this.episode,
    this._directory,
    this._current,
    this._download,
    this._selection,
    this._generation,
    this._receive,
  );

  final SubtitleMetadata initial;
  final int? season, episode;
  final SubtitleDirectory? _directory;
  final bool Function() _current;
  final SubtitleDownloader? _download;
  final Object _selection;
  final int _generation;
  final void Function(SubtitleFile) _receive;
  final _offers = Map<SubtitleOffer, SubtitleFile>.identity();
  Completer<void>? _request;
  bool _closed = false;
  bool get available => _directory != null;

  void cancel() {
    _offers.clear();
    final request = _request;
    _request = null;
    request?.complete();
  }

  void close() {
    _closed = true;
    cancel();
  }

  Future<List<SubtitleOffer>?> search({
    required String title,
    required String language,
    String year = '',
    String season = '',
    String episode = '',
    String episodeTitle = '',
  }) async {
    cancel();
    if (_closed || !_current()) throw SubtitleSearchProblem.denied;
    final directory = _directory;
    if (directory == null) throw SubtitleSearchProblem.unavailable;
    final query = subtitleQuery(
      initial: initial,
      title: title,
      language: language,
      year: year,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
    );
    // Invalidate a pending credential read synchronously. Its continuation
    // may already be queued when the viewer closes or edits this form.
    final request = _request = Completer<void>.sync();
    try {
      final response = await Future.any<List<SubtitleFile>?>([
        directory.search(query, cancelled: request.future),
        request.future.then((_) => null),
      ]).timeout(const Duration(seconds: 15));
      if (request != _request || response == null) return null;
      if (!_current()) throw SubtitleSearchProblem.denied;
      if (response.length > 100) throw SubtitleSearchProblem.malformed;
      final files = List<SubtitleFile>.of(response);
      final matches = rankSubtitles(query, [
        for (final file in files) file.metadata,
      ]);
      if (matches.isEmpty) throw SubtitleSearchProblem.empty;
      for (final match in matches) {
        final file = files[match.sourceIndex];
        _offers[SubtitleOffer._(
              file.metadata,
              match.review,
              _offers.length + 1,
            )] =
            file;
      }
      return List.unmodifiable(_offers.keys);
    } catch (error) {
      if (request != _request) return null;
      cancel();
      if (!_current()) throw SubtitleSearchProblem.denied;
      throw switch (error) {
        SubtitleSearchProblem issue => issue,
        TimeoutException() => SubtitleSearchProblem.timeout,
        _ => SubtitleSearchProblem.unknown,
      };
    } finally {
      if (_request == request) _request = null;
    }
  }

  SubtitleFile _claim(SubtitleOffer offer) {
    final file = _offers[offer];
    if (_closed || file == null) throw SubtitleSearchProblem.stale;
    if (!_current()) {
      close();
      throw SubtitleSearchProblem.selectionDenied;
    }
    cancel();
    return file;
  }

  /// Synchronous handoff for hosts with a locally prepared file. Use
  /// [chooseAsync] for a form that also supports remote delivery.
  void choose(SubtitleOffer offer) {
    if (_download != null) throw SubtitleSearchProblem.noReceiver;
    _receive(_claim(offer));
  }

  /// Only the holder of the live request may commit prepared bytes. Retiring
  /// the form is sufficient even for adapters that ignore cancellation.
  Future<bool> chooseAsync(SubtitleOffer offer) async {
    final download = _download;
    if (download == null) {
      choose(offer);
      return true;
    }
    final file = _claim(offer);
    // Revoke a pending grant read before its queued continuation can dispatch.
    final request = _request = Completer<void>.sync();
    var revoked = false;
    bool current() {
      if (request != _request || revoked) return false;
      if (_current()) return request == _request;
      revoked = true;
      return false;
    }

    final void Function()? attach;
    try {
      attach = await Future.any<void Function()?>([
        download(
          file,
          selection: _selection,
          generation: _generation,
          current: current,
          cancelled: request.future,
        ),
        request.future.then((_) => null),
      ]).timeout(const Duration(seconds: 15));
    } catch (error) {
      if (request != _request) return false;
      final allowed = current();
      if (request == _request) cancel();
      if (!allowed) throw SubtitleSearchProblem.selectionDenied;
      throw switch (error) {
        SubtitleSearchProblem issue => issue,
        TimeoutException() => SubtitleSearchProblem.downloadTimeout,
        _ => SubtitleSearchProblem.downloadUnknown,
      };
    }

    if (request != _request || attach == null) return false;
    try {
      if (!current()) throw SubtitleSearchProblem.selectionDenied;
      attach();
      return request == _request;
    } on SubtitleSearchProblem {
      // A failed native load may itself stop playback. Preserve that cause.
      rethrow;
    } catch (_) {
      throw SubtitleSearchProblem.fileUnknown;
    } finally {
      if (request == _request) _request = null;
    }
  }
}
