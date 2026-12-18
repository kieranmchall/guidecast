part of '../playback_data.dart';

/// A trusted integration may use only the subtitle grant and editorial query.
/// It must honour cancellation and never echo private fields in results.
/// No adapter is installed in production.
typedef SubtitleSearchAdapter = Future<List<SubtitleFile>> Function(
  OpenSubtitlesSession grant,
  SubtitleMetadata query, {
  required Future<void> cancelled,
});

/// Streams only the explicitly chosen result. The trusted adapter owns its
/// private file handles and must stop on cancellation. No cache is implied.
typedef SubtitleDeliveryAdapter = Stream<List<int>> Function(
  OpenSubtitlesSession grant,
  SubtitleFile file, {
  required Future<void> cancelled,
});

/// Keep only a fingerprint across the time spent choosing among results.
/// Vault handles may return fresh objects for the same saved session.
typedef _SubtitleGrant = ({Digest fingerprint, DateTime expiry});
_SubtitleGrant _stamp(OpenSubtitlesSession grant) => (
  fingerprint: sha256.convert(grant.token.codeUnits),
  expiry: grant.expiresAt,
);

typedef _IssuedSubtitle = ({
  SubtitleFile original,
  _SubtitleGrant grant,
  Tune tune,
  int account,
  int search,
});

/// One directory per signed-in library. Never retain a grant across requests.
final class SessionSubtitleDirectory implements SubtitleDirectory {
  SessionSubtitleDirectory(
    this._session,
    this._now,
    this._search, {
    SubtitleDeliveryAdapter? delivery,
  }) : _delivery = delivery;

  final XtreamOnDemandSession _session;
  final DateTime Function() _now;
  final SubtitleSearchAdapter _search;
  final SubtitleDeliveryAdapter? _delivery;
  final _issued = Expando<_IssuedSubtitle>();
  int _account = 0, _revision = 0;
  void Function(SubtitleSearchProblem)? _abort;
  bool _changing = false, _closed = false;

  /// Settings may replace a grant with the same token and expiry. Retire
  /// lookups before the write, even if the OS later rejects the change.
  void accountChanging(bool changing) {
    _changing = changing;
    if (changing) {
      _account++;
      _abort?.call(SubtitleSearchProblem.sessionChanged);
    }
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

    final revision = ++_revision;
    return _request(tune, cancelled, (grant, stop) async {
      final List<SubtitleFile> files;
      try {
        files = await _search(grant, editorial, cancelled: stop);
      } catch (error) {
        throw switch (error) {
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
      if (_delivery == null) return files;
      if (files.length > 100) throw SubtitleSearchProblem.malformed;
      final stamp = _stamp(grant);
      // Issue fresh identities even when the adapter reuses its objects.
      // Edits can drop all results without a directory retaining the list.
      return files
          .map((original) {
            final offer = SubtitleFile(original.metadata);
            _issued[offer] = (
              original: original,
              grant: stamp,
              tune: tune,
              account: _account,
              search: revision,
            );
            return offer;
          })
          .toList(growable: false);
    });
  }

  SubtitleDownloader? get downloadSubtitle =>
      _delivery == null ? null : _download;

  Future<void Function()> _download(
    SubtitleFile file, {
    required Object selection,
    required int generation,
    required bool Function() current,
    required Future<void> cancelled,
  }) async {
    final issued = _issued[file];
    if (issued == null) throw SubtitleSearchProblem.stale;
    final binding = _SubtitleTransfer(_session, selection, generation, current);

    void validate() {
      if (_closed) throw SubtitleSearchProblem.selectionDenied;
      if (_changing || issued.account != _account) {
        throw SubtitleSearchProblem.sessionChanged;
      }
      if (issued.search != _revision || issued.tune != _session._tune) {
        throw SubtitleSearchProblem.stale;
      }
      if (!_now().isBefore(issued.grant.expiry)) {
        throw SubtitleSearchProblem.downloadExpired;
      }
      binding.validate();
    }

    validate();
    final attach = await _request(issued.tune, cancelled, (grant, stop) {
      // Track selection may have changed during the first secure read.
      validate();
      final prepare = _session.downloadedSubtitles(
        (original, {required cancelled}) =>
            _delivery!(grant, original, cancelled: cancelled),
      );
      return prepare(
        issued.original,
        selection: selection,
        generation: generation,
        current: current,
        cancelled: stop,
      );
    }, expected: issued.grant);
    return () {
      // Settings can still revoke the result in the final await gap.
      validate();
      _revision++;
      attach();
    };
  }

  /// A shared lifetime for search and delivery, including both vault reads.
  Future<T> _request<T>(
    Tune tune,
    Future<void> cancelled,
    Future<T> Function(OpenSubtitlesSession, Future<void>) dispatch, {
    _SubtitleGrant? expected,
  }) async {
    final expired = expected == null
        ? SubtitleSearchProblem.expired
        : SubtitleSearchProblem.downloadExpired;
    final denied = expected == null
        ? SubtitleSearchProblem.denied
        : SubtitleSearchProblem.selectionDenied;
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
        throw denied;
      }
    }

    _abort?.call(SubtitleSearchProblem.stale);
    _abort = abort;
    cancelled.then((_) => abort(SubtitleSearchProblem.stale));
    Timer? expiry;

    Future<T> run() async {
      check();
      final grant = await _read();
      check();
      final stamp = _stamp(grant);
      if (expected != null && expected != stamp) {
        throw SubtitleSearchProblem.sessionChanged;
      }
      final remaining = grant.expiresAt.difference(_now());
      if (remaining <= Duration.zero) throw expired;
      expiry = Timer(remaining, () => abort(expired));

      late final T result;
      SubtitleSearchProblem? failure;
      try {
        result = await dispatch(grant, stop.future);
      } on SubtitleSearchProblem catch (error) {
        failure = error;
      }
      // A different vault handle can also remove or rotate the saved grant.
      check();
      final saved = await _read();
      check();
      if (_stamp(saved) != stamp) throw SubtitleSearchProblem.sessionChanged;
      if (!saved.isValidAt(_now())) throw expired;
      if (failure != null) throw failure;
      return result;
    }

    try {
      return await Future.any([
        run(),
        stop.future.then<T>((_) => throw stopped!),
      ]);
    } finally {
      expiry?.cancel();
      if (_abort == abort) _abort = null;
    }
  }
}
