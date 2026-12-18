part of '../playback_data.dart';

/// A trusted integration may use only the subtitle grant and editorial query.
/// It must honour cancellation and never echo private fields in results.
/// No adapter is installed in production.
typedef SubtitleSearchAdapter = Future<List<SubtitleFile>> Function(
  OpenSubtitlesSession grant,
  SubtitleMetadata query, {
  required Future<void> cancelled,
});

/// One directory per signed-in library. Never retain a grant across requests.
final class SessionSubtitleDirectory implements SubtitleDirectory {
  SessionSubtitleDirectory(this._session, this._now, this._search);

  final XtreamOnDemandSession _session;
  final DateTime Function() _now;
  final SubtitleSearchAdapter _search;
  void Function(SubtitleSearchProblem)? _abort;
  bool _changing = false, _closed = false;

  /// Settings may replace a grant with the same token and expiry. Retire
  /// lookups before the write, even if the OS later rejects the change.
  void accountChanging(bool changing) {
    _changing = changing;
    if (changing) _abort?.call(SubtitleSearchProblem.sessionChanged);
  }

  void close() {
    _closed = true;
    _abort?.call(SubtitleSearchProblem.denied);
  }

  Future<OpenSubtitlesSession> _read() async {
    try {
      return await _session._vault.read(VaultKey.openSubtitles);
    } catch (error) {
      throw switch (error) {
        VaultFailure.missing => SubtitleSearchProblem.notConnected,
        VaultFailure.inaccessible => SubtitleSearchProblem.sessionInaccessible,
        VaultFailure.denied => SubtitleSearchProblem.sessionDenied,
        VaultFailure.failed => SubtitleSearchProblem.sessionStorage,
        VaultFailure.invalid => SubtitleSearchProblem.sessionInvalid,
        VaultFailure.cleanupRequired => SubtitleSearchProblem.sessionCleanup,
        VaultFailure.closed => SubtitleSearchProblem.sessionClosed,
        _ => SubtitleSearchProblem.sessionUnknown,
      };
    }
  }

  @override
  Future<List<SubtitleFile>> search(
    SubtitleMetadata query, {
    required Future<void> cancelled,
  }) async {
    final tune = _session._tune;
    if (_closed || tune == null) throw SubtitleSearchProblem.denied;
    if (_changing) throw SubtitleSearchProblem.sessionChanged;

    // Validate direct calls too. Forward only editorial metadata.
    final editorial = subtitleQuery(
      initial: query,
      title: query.title,
      language: query.language,
      year: query.year?.toString() ?? '',
      season: query.number?.$1.toString() ?? '',
      episode: query.number?.$2.toString() ?? '',
      episodeTitle: query.episodeTitle ?? '',
    );

    // Notify the adapter before Settings can dispatch a vault mutation.
    // An already queued service continuation must see the revocation too.
    final stop = Completer<void>.sync();
    SubtitleSearchProblem? stopped;
    void abort(SubtitleSearchProblem reason) {
      if (stop.isCompleted) return;
      stopped = reason;
      stop.complete();
    }

    void check() {
      if (stopped case final reason?) throw reason;
      if (!identical(tune, _session._tune) ||
          !_session.canSearchSubtitles(tune.generation)) {
        throw SubtitleSearchProblem.denied;
      }
    }

    _abort?.call(SubtitleSearchProblem.stale);
    _abort = abort;
    cancelled.then((_) => abort(SubtitleSearchProblem.stale));
    Timer? expiry;

    Future<List<SubtitleFile>> run() async {
      check();
      final grant = await _read();
      // A relock can occur without sending an event while the vault is busy.
      check();
      final remaining = grant.expiresAt.difference(_now());
      if (remaining <= Duration.zero) throw SubtitleSearchProblem.expired;
      expiry = Timer(remaining, () => abort(SubtitleSearchProblem.expired));

      List<SubtitleFile>? files;
      SubtitleSearchProblem? failure;
      try {
        files = await _search(grant, editorial, cancelled: stop.future);
      } catch (error) {
        failure = switch (error) {
          SubtitleSearchProblem.empty ||
          SubtitleSearchProblem.expired ||
          SubtitleSearchProblem.quota ||
          SubtitleSearchProblem.offline ||
          SubtitleSearchProblem.malformed ||
          SubtitleSearchProblem.timeout => error as SubtitleSearchProblem,
          TimeoutException() => SubtitleSearchProblem.timeout,
          _ => SubtitleSearchProblem.unknown,
        };
      }

      // A different vault handle can also remove or rotate the saved grant.
      check();
      final saved = await _read();
      check();
      if (grant.token != saved.token || grant.expiresAt != saved.expiresAt) {
        throw SubtitleSearchProblem.sessionChanged;
      }
      if (!grant.isValidAt(_now())) throw SubtitleSearchProblem.expired;
      if (failure != null) throw failure;
      return files!;
    }

    try {
      return await Future.any([
        run(),
        stop.future.then<List<SubtitleFile>>((_) => throw stopped!),
      ]);
    } finally {
      expiry?.cancel();
      if (_abort == abort) _abort = null;
    }
  }
}
