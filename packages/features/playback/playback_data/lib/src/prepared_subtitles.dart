part of '../playback_data.dart';

/// Safe failures reported by an injected byte source. Never pass service
/// details, locations, or response text to the application.
enum SubtitleFetchFailure {
  expired,
  quota,
  offline,
  missing,
  timeout,
  interrupted,
}

/// Keep only a flag after the operation finishes. A caller may never complete
/// its cancellation future, so detach callbacks that capture the session.
final class _SubtitleCancellation {
  _SubtitleCancellation(Future<void> signal) {
    unawaited(
      signal.then<void>((_) => _stop(), onError: (Object _) => _stop()),
    );
  }

  bool cancelled = false;
  void Function()? onCancel;

  void _stop() {
    if (cancelled) return;
    cancelled = true;
    final abort = onCancel;
    onCancel = null;
    abort?.call();
  }
}

/// Capture one binding before requesting any bytes. Even a track change
/// on the same video must invalidate a pending attachment.
final class _SubtitleTransfer {
  _SubtitleTransfer(
    this.session,
    this.selection,
    this.generation,
    this.current, {
    this.cancellation,
  }) : binding = session._tracks,
       revision = session._saved?.revision;

  final XtreamOnDemandSession session;
  final Object selection;
  final int generation;
  final bool Function() current;
  final _TrackBinding? binding;
  final int? revision;
  final _SubtitleCancellation? cancellation;
  bool get identify =>
      session._saved != null && binding?.event.videoFingerprint != null;

  void validate() {
    if (cancellation?.cancelled == true) throw SubtitleSearchProblem.stale;
    final bound = binding;
    if (bound == null ||
        !identical(bound, session._tracks) ||
        revision != session._saved?.revision ||
        !identical(selection, session._corrections?._item.selectionToken) ||
        generation != bound.event.generation ||
        !bound.active()) {
      throw SubtitleSearchProblem.fileStale;
    }
    if (!current() || !session.canSearchSubtitles(generation)) {
      throw SubtitleSearchProblem.selectionDenied;
    }
    // A synchronous access callback can itself retire the request.
    if (cancellation?.cancelled == true) throw SubtitleSearchProblem.stale;
  }

  Future<List<int>> receive(
    Stream<List<int>> Function() open,
    _SubtitleCancellation stop,
  ) async {
    // Let an already completed signal run before spending a download.
    await null;
    validate();
    _requireAttachment(session._engine, identify);
    final bytes = await _downloadBytes(open, stop, validate);
    validate();
    return bytes;
  }

  void attach(
    SubtitleDocument Function() prepare, {
    _IssuedSubtitle? download,
  }) {
    final (digest, document) = _attachPrepared(
      session._engine,
      prepare,
      validate,
      expected: binding?.event,
      identify: identify,
    );
    if (!identical(binding, session._tracks)) return;
    session._selections?.attached(
      binding!,
      digest ?? sha256.convert(document.bytes).toString(),
    );
    if (digest != null) {
      session._saved?.selected(
        binding!,
        digest: digest,
        // Keep the parser's immutable copy, never an adapter's buffer.
        download: download == null
            ? null
            : _ReplayFile(download.grant, download.account, document),
      );
    }
  }
}

extension PreparedSubtitles on XtreamOnDemandSession {
  /// The source resolves the exact directory result privately. Search never
  /// invokes it. No partial file, location or transport detail reaches the player.
  /// A synchronous cancellation signal retires prepared bytes in the same
  /// turn. Until an asynchronous signal arrives, current() must reflect any
  /// dismissal, including one immediately before the attachment command.
  SubtitleDownloader downloadedSubtitles(
    Stream<List<int>> Function(
      SubtitleFile file, {
      required Future<void> cancelled,
    })
    fetch,
  ) =>
      (
        file, {
        required selection,
        required generation,
        required current,
        required cancelled,
      }) async {
        final stop = _SubtitleCancellation(cancelled);
        final transfer = _SubtitleTransfer(
          this,
          selection,
          generation,
          current,
          cancellation: stop,
        );
        final bytes = await transfer.receive(
          () => fetch(file, cancelled: cancelled),
          stop,
        );
        return () => transfer.attach(() => SubtitleDocument.subRip(bytes));
      };

  /// The reader is local and synchronous. Never perform network or
  /// filesystem I/O in this callback.
  SubtitleReceiver preparedSubtitles(
    List<int>? Function(SubtitleFile) read,
  ) => (file, {required selection, required generation, required current}) {
    final transfer = _SubtitleTransfer(this, selection, generation, current);
    transfer.attach(() => _readSubtitle(() => read(file), transfer.validate));
  };
}

/// Bound the total, copy chunks immediately and detach on cancellation even
/// when a source never sends another event or its cleanup stalls.
Future<List<int>> _downloadBytes(
  Stream<List<int>> Function() open,
  _SubtitleCancellation stop,
  void Function() validate,
) async {
  final bytes = <int>[];
  final done = Completer<void>();
  void fail(SubtitleSearchProblem issue) {
    if (!done.isCompleted) done.completeError(issue);
  }

  void failed(Object error) {
    fail(switch (error) {
      SubtitleFetchFailure.expired => SubtitleSearchProblem.downloadExpired,
      SubtitleFetchFailure.quota => SubtitleSearchProblem.downloadQuota,
      SubtitleFetchFailure.offline => SubtitleSearchProblem.downloadOffline,
      SubtitleFetchFailure.missing => SubtitleSearchProblem.downloadMissing,
      TimeoutException() ||
      SubtitleFetchFailure.timeout => SubtitleSearchProblem.downloadTimeout,
      SubtitleFetchFailure.interrupted =>
        SubtitleSearchProblem.downloadInterrupted,
      _ =>
        bytes.isEmpty
            ? SubtitleSearchProblem.downloadUnknown
            : SubtitleSearchProblem.downloadInterrupted,
    });
  }

  if (stop.cancelled) throw SubtitleSearchProblem.stale;
  stop.onCancel = () => fail(SubtitleSearchProblem.stale);
  StreamSubscription<List<int>>? subscription;
  try {
    subscription = open().listen(
      (chunk) {
        if (done.isCompleted) return;
        try {
          validate();
          final length = chunk.length;
          if (length > SubtitleDocument.maxBytes - bytes.length) {
            return fail(SubtitleSearchProblem.downloadSize);
          }
          for (var i = 0; i < length; i++) {
            final byte = chunk[i];
            if (byte < 0 || byte > 255) {
              return fail(SubtitleSearchProblem.downloadInvalid);
            }
            bytes.add(byte);
          }
        } on SubtitleSearchProblem catch (error) {
          fail(error);
        } catch (_) {
          fail(SubtitleSearchProblem.downloadInvalid);
        }
      },
      onError: failed,
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
  } catch (error) {
    failed(error);
  }
  try {
    await done.future;
    if (bytes.isEmpty) throw SubtitleSearchProblem.downloadEmpty;
    return bytes;
  } finally {
    stop.onCancel = null;
    final active = subscription;
    if (active != null) Future<void>.sync(active.cancel).ignore();
  }
}

void _requireAttachment(PlayerEngine engine, bool identify) {
  if (engine is! SubtitleAttachment ||
      (identify && engine is! SubtitleIdentity)) {
    throw SubtitleSearchProblem.fileUnsupported;
  }
}

SubtitleDocument _serviceDocument(
  List<int> bytes,
  OpenSubtitlesSession grant,
  SubtitleSearchProblem rejection,
) {
  final echoes = SecretEchoCheck([grant.token]);
  return _loadSubtitle(
    () => SubtitleDocument.subRip(
      bytes,
      checkText: (line) {
        if (echoes.containsCredential(line)) throw rejection;
      },
    ),
  );
}

SubtitleDocument _readSubtitle(
  List<int>? Function() read,
  void Function() validate, {
  bool restoring = false,
}) {
  final List<int>? source;
  try {
    source = read();
  } catch (error) {
    validate();
    // Only a saved-file lookup has a session-bound source. Keep all
    // other callback failures on the fixed read-failure path.
    if (restoring &&
        (identical(error, SubtitleSearchProblem.lookupRevoked) ||
            identical(error, SubtitleSearchProblem.sourceRetired))) {
      rethrow;
    }
    throw SubtitleSearchProblem.fileRead;
  }
  validate();
  if (source == null) throw SubtitleSearchProblem.fileMissing;
  return SubtitleDocument.subRip(source);
}

(String?, SubtitleDocument) _attachPrepared(
  PlayerEngine engine,
  SubtitleDocument Function() prepare,
  void Function() validate, {
  required TracksChanged? expected,
  required bool identify,
  String? expectedDigest,
  bool verifyBytes = false,
}) {
  if (expected == null) throw SubtitleSearchProblem.fileStale;
  validate();
  _requireAttachment(engine, identify);
  return _loadSubtitle(() {
    final document = prepare();
    final digest = identify
        ? (engine as SubtitleIdentity).subtitleFileDigest(document)
        : null;
    validate();
    if (expectedDigest != null &&
        (digest != expectedDigest ||
            (verifyBytes &&
                sha256.convert(document.bytes).toString() != expectedDigest))) {
      throw SubtitleSearchProblem.fileChanged;
    }
    (engine as SubtitleAttachment).attachSubtitle(document, expected: expected);
    return (digest, document);
  });
}

T _loadSubtitle<T>(T Function() load) {
  try {
    return load();
  } on SubtitleSearchProblem {
    rethrow;
  } on SubtitleLoadFailure catch (error) {
    throw switch (error) {
      SubtitleLoadFailure.size => SubtitleSearchProblem.fileSize,
      SubtitleLoadFailure.encoding => SubtitleSearchProblem.fileEncoding,
      SubtitleLoadFailure.syntax => SubtitleSearchProblem.fileSyntax,
      SubtitleLoadFailure.timing => SubtitleSearchProblem.fileTiming,
      SubtitleLoadFailure.empty => SubtitleSearchProblem.fileEmpty,
      SubtitleLoadFailure.text => SubtitleSearchProblem.fileText,
      SubtitleLoadFailure.stale => SubtitleSearchProblem.fileStale,
      SubtitleLoadFailure.unsupported => SubtitleSearchProblem.fileUnsupported,
      SubtitleLoadFailure.limit => SubtitleSearchProblem.fileLimit,
      SubtitleLoadFailure.allocation => SubtitleSearchProblem.fileAllocation,
      SubtitleLoadFailure.registration =>
        SubtitleSearchProblem.fileRegistration,
      SubtitleLoadFailure.reader => SubtitleSearchProblem.fileReader,
      SubtitleLoadFailure.load => SubtitleSearchProblem.fileLoad,
      SubtitleLoadFailure.restoreReader =>
        SubtitleSearchProblem.fileRestoreReader,
      SubtitleLoadFailure.track => SubtitleSearchProblem.fileTrack,
      SubtitleLoadFailure.delay => SubtitleSearchProblem.fileDelay,
      SubtitleLoadFailure.selection => SubtitleSearchProblem.fileSelection,
      SubtitleLoadFailure.unknown => SubtitleSearchProblem.fileUnknown,
    };
  } catch (_) {
    throw SubtitleSearchProblem.fileUnknown;
  }
}
