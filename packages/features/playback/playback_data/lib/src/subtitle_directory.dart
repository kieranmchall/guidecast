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

/// A validated download awaiting acknowledgement or available for replay.
/// Keep only a grant fingerprint and the exact bytes, never the service token.
final class _ReplayFile {
  _ReplayFile(this.grant, this.account, this.document);
  final _SubtitleGrant grant;
  final int account;
  final SubtitleDocument document;
  List<int> get bytes => document.bytes;
}

/// One directory per signed-in library. Never retain a grant across requests.
final class SessionSubtitleDirectory implements SubtitleDirectory {
  SessionSubtitleDirectory(
    this._session,
    this._now,
    this._search, {
    SubtitleDeliveryAdapter? delivery,
    bool reuseDownloads = false,
    SubtitleArchive? archive,
    void Function()? clearInactiveArchive,
    VaultAccount? account,
  }) : _delivery = delivery,
       _installation = account?.id ?? '',
       _clearInactiveArchive = clearInactiveArchive,
       _archive = reuseDownloads && delivery != null ? archive : null {
    // Restart reuse additionally requires a private, explicitly supplied archive.
    if (reuseDownloads && delivery != null) {
      _session._replay?.close();
      _session._replay = this;
    }
  }

  final XtreamOnDemandSession _session;
  final String _installation;
  final SubtitleArchive? _archive;
  // A host can grant cleanup alone for files left by a previous launch.
  // This never enables replay, reads or new writes.
  final void Function()? _clearInactiveArchive;
  final DateTime Function() _now;
  final SubtitleSearchAdapter _search;
  final SubtitleDeliveryAdapter? _delivery;
  final _issued = Expando<_IssuedSubtitle>();
  int _account = 0, _revision = 0;
  void Function(SubtitleSearchProblem)? _abort;
  bool _changing = false, _closed = false;
  // Losing grant access can coincide with temporary storage failure. Keep
  // relock and Settings able to revoke even when replay must stay disabled.
  bool _revocationPending = false;

  /// The host must not replace this directory and discard a pending cleanup.
  bool get revocationPending => _revocationPending;
  bool get isClosed => _closed;

  // Four confirmed files (at most 1 MiB), plus one pending selection.
  // A digest alone is insufficient. Check the item and video as well.
  final _files = <(SubtitleKey, String), _ReplayFile>{};

  _SubtitleGrant? _lastGrant;

  void _forget({bool retire = true}) {
    _account++;
    _lastGrant = null;
    _files.clear();
    if (identical(_session._replay, this)) _session._saved?.revokeDownload();
    if (retire) {
      try {
        _retireArchive();
      } catch (_) {
        // Preserve the original failure. Until a successful revocation,
        // block replay and retry cleanup before the next service request.
      }
    }
  }

  void _check(_ReplayFile file) {
    final now = _now();
    if (_closed ||
        _revocationPending ||
        _changing ||
        file.account != _account) {
      throw SubtitleSearchProblem.lookupRevoked;
    }
    if (!now.isBefore(file.grant.expiry)) {
      _forget();
      throw SubtitleSearchProblem.expired;
    }
  }

  void _remember(SubtitleKey key, String digest, _ReplayFile file) {
    _check(file);
    final slot = (key, digest);
    _files.remove(slot);
    if (_files.length == SubtitleChoices.archiveLimit)
      _files.remove(_files.keys.first);
    _files[slot] = file;
  }

  // A different vault handle can revoke the grant between tunes. Never
  // delay video startup or authorize replay from the digest alone.
  Future<void> _authorize(_ReplayFile file, void Function() validate) async {
    validate();
    final current = _stamp(await _read(validate));
    if (current != file.grant) throw SubtitleSearchProblem.sessionChanged;
  }

  /// Retire access on a protection change, including between tunes.
  void revokeAccess() {
    if (_closed) return;
    _forget(retire: false);
    _abort?.call(SubtitleSearchProblem.denied);
    // An earlier launch may have granted reuse with another configuration.
    _retireArchive();
  }

  /// Settings may replace a grant with the same token and expiry. Retire
  /// lookups before the write, even if the OS later rejects the change.
  void accountChanging(bool changing) {
    _changing = changing;
    if (changing) {
      _forget(retire: false);
      _abort?.call(SubtitleSearchProblem.sessionChanged);
      _retireArchive();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    // Preserve approved files on normal exit. Give a failed revocation one
    // final attempt before the library closes its database.
    _forget(retire: _revocationPending);
    if (identical(_session._replay, this)) _session._replay = null;
    _abort?.call(SubtitleSearchProblem.denied);
  }

  Future<OpenSubtitlesSession> _read(void Function() check) async {
    final OpenSubtitlesSession grant;
    try {
      grant = await _session._vault.read(VaultKey.openSubtitles);
    } catch (error) {
      check();
      _forget();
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
    // Only a current request may retire old bytes. This also catches a
    // rotation observed by search between two visits to the same video.
    check();
    // The library may have a durable link from an earlier authorized
    // launch even when this launch cannot read or retain subtitle files.
    final stamp = _stamp(grant);
    try {
      var retire =
          _revocationPending || (_lastGrant != null && stamp != _lastGrant);
      if (!retire && _lastGrant == null) {
        final sample = _session._db.subtitleChoices.archiveSample();
        retire = sample != null && sample.proof != _proof(stamp, sample.nonce);
      }
      if (retire) {
        _forget(retire: false);
        _retireArchive();
      }
    } catch (error) {
      throw switch (error) {
        DatabaseFailure.invalid => SubtitleSearchProblem.archiveCheckInvalid,
        DatabaseFailure.busy => SubtitleSearchProblem.archiveCheckBusy,
        DatabaseFailure.closed => SubtitleSearchProblem.archiveCheckClosed,
        DatabaseFailure.finished => SubtitleSearchProblem.archiveCheckFinished,
        DatabaseFailure.storage => SubtitleSearchProblem.archiveCheckStorage,
        DatabaseFailure.migration =>
          SubtitleSearchProblem.archiveCheckMigration,
        _ => SubtitleSearchProblem.archiveCheckUnknown,
      };
    }
    _lastGrant = stamp;
    return grant;
  }

  @override
  Future<List<SubtitleFile>> search(
    SubtitleMetadata query, {
    required Future<void> cancelled,
  }) async {
    final cancellation = _SubtitleCancellation(cancelled);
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
    return _request(tune, cancellation, (grant, stop) async {
      final List<SubtitleFile> files;
      try {
        final response = await _search(grant, editorial, cancelled: stop);
        if (response.length > 100) throw SubtitleSearchProblem.malformed;
        // Snapshot before checking, including for search-only integrations.
        // A later adapter mutation must not replace an inspected result.
        files = List.unmodifiable(response);
        final echoes = SecretEchoCheck([grant.token]);
        for (final file in files) {
          checkSubtitleMetadata(file.metadata, echoes);
        }
      } catch (error) {
        throw switch (error) {
          SubtitleSearchProblem.empty ||
          SubtitleSearchProblem.expired ||
          SubtitleSearchProblem.quota ||
          SubtitleSearchProblem.forbidden ||
          SubtitleSearchProblem.server ||
          SubtitleSearchProblem.redirect ||
          SubtitleSearchProblem.offline ||
          SubtitleSearchProblem.malformed ||
          SubtitleSearchProblem.searchPrivate ||
          SubtitleSearchProblem.timeout => error as SubtitleSearchProblem,
          TimeoutException() => SubtitleSearchProblem.timeout,
          _ => SubtitleSearchProblem.unknown,
        };
      }
      if (_delivery == null) return files;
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
    // The caller can still retire the prepared command after the directory
    // has released its active request and its internal stop signal.
    final cancellation = _SubtitleCancellation(cancelled);
    final issued = _issued[file];
    if (issued == null) throw SubtitleSearchProblem.stale;
    final binding = _SubtitleTransfer(
      _session,
      selection,
      generation,
      current,
      cancellation: cancellation,
    );

    void validate() {
      if (_closed || _revocationPending)
        throw SubtitleSearchProblem.selectionDenied;
      if (_changing || issued.account != _account) {
        throw SubtitleSearchProblem.sessionChanged;
      }
      if (issued.search != _revision || issued.tune != _session._tune) {
        throw SubtitleSearchProblem.stale;
      }
      if (!_now().isBefore(issued.grant.expiry)) {
        if (_lastGrant == issued.grant) _forget();
        throw SubtitleSearchProblem.downloadExpired;
      }
      binding.validate();
    }

    validate();
    final document = await _request(issued.tune, cancellation, (
      grant,
      stop,
    ) async {
      // Track selection may have changed during the first secure read.
      validate();
      final bytes = await binding.receive(
        () => _delivery!(grant, issued.original, cancelled: stop),
        _SubtitleCancellation(stop),
      );
      return _serviceDocument(
        bytes,
        grant,
        SubtitleSearchProblem.downloadPrivate,
      );
    }, expected: issued.grant);
    return () {
      // Settings can still revoke the result in the final await gap.
      validate();
      _revision++;
      binding.attach(
        () => document,
        download: identical(_session._replay, this) ? issued : null,
      );
    };
  }

  /// A shared lifetime for search and delivery, including both vault reads.
  Future<T> _request<T>(
    Tune tune,
    _SubtitleCancellation cancellation,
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
    if (cancellation.cancelled) throw SubtitleSearchProblem.stale;
    _abort = abort;
    cancellation.onCancel = () => abort(SubtitleSearchProblem.stale);
    Timer? expiry;

    Future<T> run() async {
      check();
      final grant = await _read(check);
      check();
      final stamp = _stamp(grant);
      if (expected != null && expected != stamp) {
        throw SubtitleSearchProblem.sessionChanged;
      }
      void expire() {
        if (_lastGrant == stamp && stopped == null) _forget();
      }

      final remaining = grant.expiresAt.difference(_now());
      if (remaining <= Duration.zero) {
        expire();
        throw expired;
      }
      expiry = Timer(remaining, () {
        expire();
        abort(expired);
      });

      late final T result;
      SubtitleSearchProblem? failure;
      try {
        result = await dispatch(grant, stop.future);
      } on SubtitleSearchProblem catch (error) {
        // A service may retire a grant before the saved expiry. Revoke
        // replay immediately, even if the final vault read stalls.
        if (error == expired) expire();
        failure = error;
      }
      // A different vault handle can also remove or rotate the saved grant.
      check();
      final saved = await _read(check);
      check();
      if (_stamp(saved) != stamp) throw SubtitleSearchProblem.sessionChanged;
      if (!saved.isValidAt(_now())) {
        expire();
        throw expired;
      }
      if (failure != null) throw failure;
      return result;
    }

    try {
      return await Future.any([
        run(),
        stop.future.then<T>((_) => throw stopped!),
      ]);
    } finally {
      cancellation.onCancel = null;
      expiry?.cancel();
      if (_abort == abort) _abort = null;
    }
  }
}
