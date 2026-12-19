part of '../database_sqlite.dart';

/// Monotonic VM microseconds from a completed background publication.
/// COMMIT includes any automatic checkpoint. The optional drain and PASSIVE
/// retry are separate intervals, absent when that operation was skipped.
final class PublicationTiming {
  PublicationTiming._();

  late final int committing, committed, closing, closed;
  (int, int)? _drain, _passive;
  (int, int)? get drain => _drain;
  (int, int)? get passive => _passive;
}

enum _Command { abort }

final class _Drain {
  const _Drain(this.reply);
  final SendPort reply;
}

Future<bool> _drain(SendPort replies) async {
  final permit = ReceivePort();
  try {
    replies.send(_Drain(permit.sendPort));
    // Never wait indefinitely for an unrelated or stalled reader. An
    // expired request skips maintenance without forcing a reader to stop.
    return await permit.first.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => false,
        ) ==
        true;
  } finally {
    permit.close();
  }
}

/// SQLite's automatic checkpoint can leave a large committed publication
/// entirely in the WAL when an older search pins a read mark. Closing the
/// reader alone does not retry it. Give the existing writer one passive
/// attempt after those searches release their snapshots. Other connections
/// remain free to read and write, even when they keep the WAL pinned.
Future<void> _checkpointPublication(
  Database db,
  SendPort replies,
  PublicationTiming? timing,
) async {
  // Older SQLite may interpret an unfamiliar checkpoint mode as PASSIVE.
  // Only inspect NOOP status on the supported native engine generation.
  if (sqlite3.version.versionNumber < 3054000) return;
  try {
    final rows = db.select('PRAGMA main.wal_checkpoint(NOOP)');
    if (rows.length != 1) return;
    final status = rows.single;
    final log = status['log'];
    final copied = status['checkpointed'];
    // Respect the default 1,000-frame automatic checkpoint threshold.
    if (status['busy'] != 0 ||
        log is! int ||
        copied is! int ||
        copied < 0 ||
        log - copied < 1000)
      return;
    final start = timing == null ? 0 : Timeline.now;
    final ready = await _drain(replies);
    timing?._drain = (start, Timeline.now);
    if (ready) {
      final checkpoint = timing == null ? 0 : Timeline.now;
      try {
        db.execute('PRAGMA main.wal_checkpoint(PASSIVE)');
      } finally {
        timing?._passive = (checkpoint, Timeline.now);
      }
    }
  } on SqliteException {
    // A failed optional checkpoint leaves the committed WAL authoritative.
    // Never report a rolled-back import or repeat the publication.
  }
}

final class _Commit {
  const _Commit(this.success);
  final DateTime? success;
}

/// Each writer owns its connection, including the temporary tables. Pass
/// only validated records and acknowledgements across the isolate boundary.
Future<PublicationTiming?> _write(
  String path,
  Enum kind,
  SendPort replies,
  bool trace,
) => Isolate.run(() async {
  final store = _connect(path, writer: true, guide: kind is GuideSource);
  final timing = store._writerTiming = trace ? PublicationTiming._() : null;
  final commands = ReceivePort();
  try {
    final BatchLoad<Object> tx = switch (kind) {
      LibraryKind() => store.beginSection(kind),
      GuideSource() => store.beginGuide(kind),
      _ => throw DatabaseFailure.invalid,
    };
    replies.send(commands.sendPort);
    await for (final message in commands) {
      switch (message) {
        case _Commit(:final success):
          await tx.finish(success: success);
          await _checkpointPublication(store._db, replies, timing);
          return timing;
        case _Command.abort:
          return null;
        case List<LibraryRow>():
          if (tx is! SectionTransaction) throw DatabaseFailure.invalid;
          tx.stage(message);
          replies.send(true);
        case List<GuideEntry>():
          if (tx is! GuideLoad) throw DatabaseFailure.invalid;
          tx.stage(message);
          replies.send(true);
        default:
          throw DatabaseFailure.invalid;
      }
    }
    return null;
  } finally {
    commands.close();
    timing?.closing = Timeline.now;
    store.close();
    timing?.closed = Timeline.now;
  }
});

final class _BackgroundLoad<T> implements BatchLoad<T> {
  _BackgroundLoad(_SqliteStore owner, Enum kind, this._release)
    : _observe = owner._onPublicationTiming {
    _replies.listen((message) {
      if (message is SendPort) {
        _port = message;
        if (_aborted) message.send(_Command.abort);
        _ready.complete();
      } else if (message is _Drain) {
        owner.readers.drain(_done, () => message.reply.send(true));
      } else {
        _ack?.complete();
      }
    });
    _done = _write(owner._path, kind, _replies.sendPort, _observe != null)
        .catchError((Object error) {
          _error = error is DatabaseFailure ? error : DatabaseFailure.storage;
          return null;
        })
        .whenComplete(() {
          _replies.close();
          if (!_ready.isCompleted) _ready.complete();
          final pending = _ack;
          if (pending != null && !pending.isCompleted) pending.complete();
        });
  }
  final void Function(bool published) _release;
  final _replies = ReceivePort();
  final _ready = Completer<void>();
  final void Function(PublicationTiming)? _observe;
  late final Future<PublicationTiming?> _done;
  SendPort? _port;
  Completer<void>? _ack;
  DatabaseFailure? _error;
  bool _aborted = false;
  bool _committing = false;

  void _check() {
    if (_aborted || _committing) throw DatabaseFailure.finished;
    if (_ack != null) throw DatabaseFailure.busy;
    if (_error case final error?) throw error;
  }

  @override
  Future<void> add(List<T> rows) async {
    await _ready.future;
    try {
      _check();
      if (rows.isEmpty ||
          rows.length >
              (T == GuideEntry ? GuideLoad.maximum : ChannelBatch.maximum))
        throw DatabaseFailure.invalid;
      final ack = _ack = Completer<void>();
      _port!.send(rows);
      await ack.future;
      _ack = null;
      _check();
    } catch (_) {
      rollback();
      rethrow;
    }
  }

  @override
  Future<void> finish({DateTime? success}) async {
    await _ready.future;
    try {
      _check();
    } catch (_) {
      rollback();
      rethrow;
    }
    _committing = true;
    _port!.send(_Commit(success));
    final timing = await _done;
    _release(_error == null);
    if (_error case final error?) throw error;
    if (timing != null) _observe!(timing);
  }

  @override
  void rollback() {
    if (_aborted || _committing) return;
    _aborted = true;
    _port?.send(_Command.abort);
    _release(false);
  }
}
