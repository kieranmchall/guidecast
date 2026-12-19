part of '../database_sqlite.dart';

enum _Command { abort }

final class _Commit {
  const _Commit(this.success);
  final DateTime? success;
}

/// Each writer owns its connection, including the temporary tables. Pass
/// only validated records and acknowledgements across the isolate boundary.
Future<void> _write(String path, Enum kind, SendPort replies) =>
    Isolate.run(() async {
      final store = _connect(path, writer: true, guide: kind is GuideSource);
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
              return;
            case _Command.abort:
              return;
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
      } finally {
        commands.close();
        store.close();
      }
    });

final class _BackgroundLoad<T> implements BatchLoad<T> {
  _BackgroundLoad(String path, Enum kind, this._release) {
    _replies.listen((message) {
      if (message is SendPort) {
        _port = message;
        if (_aborted) message.send(_Command.abort);
        _ready.complete();
      } else {
        _ack?.complete();
      }
    });
    _done = _write(path, kind, _replies.sendPort)
        .catchError((Object error) {
          _error = switch (error) {
            DatabaseFailure() => error,
            GuideWriteFailure() => error,
            _ => DatabaseFailure.storage,
          };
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
  late final Future<void> _done;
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
    await _done;
    _release(_error == null);
    if (_error case final error?) throw error;
  }

  @override
  void rollback() {
    if (_aborted || _committing) return;
    _aborted = true;
    _port?.send(_Command.abort);
    _release(false);
  }
}
