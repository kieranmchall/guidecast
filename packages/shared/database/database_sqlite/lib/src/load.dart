part of '../database_sqlite.dart';

/// Monotonic VM microseconds from a completed background publication.
/// On supported engines the worker defers its automatic checkpoint until
/// after COMMIT. The drain and PASSIVE intervals are absent for small writes.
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

Future<void> _drain(SendPort replies) async {
  final permit = ReceivePort();
  try {
    replies.send(_Drain(permit.sendPort));
    // A stalled reader cannot veto the normal PASSIVE attempt. SQLite
    // will stop at any read mark that remains after the deadline.
    await permit.first.timeout(
      const Duration(milliseconds: 500),
      onTimeout: () => null,
    );
  } finally {
    permit.close();
  }
}

/// Only the single-use background writer changes its connection-local
/// checkpoint hook. Preserve SQLite's threshold and sync policy. Older
/// engines may interpret an unfamiliar NOOP mode as PASSIVE.
int? _deferCheckpoint(Database db) {
  if (sqlite3.version.versionNumber < 3054000) return null;
  try {
    final limit = db
        .select('PRAGMA wal_autocheckpoint')
        .firstOrNull
        ?.values
        .firstOrNull;
    if (limit is! int || limit <= 0) return null;
    db.execute('PRAGMA wal_autocheckpoint = 0');
    return limit;
  } on SqliteException {
    return null;
  }
}

Future<void> _checkpointPublication(
  Database db,
  SendPort replies,
  PublicationTiming? timing,
  int limit,
) async {
  try {
    final rows = db.select('PRAGMA main.wal_checkpoint(NOOP)');
    if (rows.length != 1) return;
    final status = rows.single;
    final log = status['log'];
    final copied = status['checkpointed'];
    // Match the automatic hook's total frame threshold even when an
    // earlier passive checkpoint copied only part of the WAL.
    if (status['busy'] != 0 ||
        log is! int ||
        copied is! int ||
        copied < 0 ||
        log < limit ||
        copied == log)
      return;
    final start = timing == null ? 0 : Timeline.now;
    await _drain(replies);
    timing?._drain = (start, Timeline.now);
    final checkpoint = timing == null ? 0 : Timeline.now;
    try {
      db.execute('PRAGMA main.wal_checkpoint(PASSIVE)');
    } finally {
      timing?._passive = (checkpoint, Timeline.now);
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
          final limit = _deferCheckpoint(store._db);
          await tx.finish(success: success);
          if (limit != null) {
            await _checkpointPublication(store._db, replies, timing, limit);
          }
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
  _BackgroundLoad(_SqliteStore owner, Enum kind, this._release, this._publish)
    : _observe = owner._onPublicationTiming {
    _replies.listen((message) {
      if (message is SendPort) {
        _port = message;
        if (_aborted) message.send(_Command.abort);
        _ready.complete();
      } else if (message is _Drain) {
        // The transaction is committed. Revoke old results before readers
        // retire, but retain the busy guard until the writer has closed.
        _notify();
        owner.readers.drain(_done, () => message.reply.send(true));
      } else {
        _ack?.complete();
      }
    });
    _done = _write(owner._path, kind, _replies.sendPort, _observe != null)
        .catchError((Object error) {
          _error = switch (error) {
            DatabaseFailure() => error,
            GuideWriteFailure() => error,
            _ => DatabaseFailure.storage,
          };
          return null;
        })
        .whenComplete(() {
          _replies.close();
          if (!_ready.isCompleted) _ready.complete();
          final pending = _ack;
          if (pending != null && !pending.isCompleted) pending.complete();
        });
  }
  final void Function() _release, _publish;
  bool _notified = false;

  void _notify() {
    if (_notified) return;
    _notified = true;
    _publish();
  }

  final _replies = ReceivePort();
  final _ready = Completer<void>();
  final void Function(PublicationTiming)? _observe;
  late final Future<PublicationTiming?> _done;
  SendPort? _port;
  Completer<void>? _ack;
  Exception? _error;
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
    _release();
    if (_error case final error?) throw error;
    _notify();
    if (timing != null) _observe!(timing);
  }

  @override
  void rollback() {
    if (_aborted || _committing) return;
    _aborted = true;
    _port?.send(_Command.abort);
    _release();
  }
}
