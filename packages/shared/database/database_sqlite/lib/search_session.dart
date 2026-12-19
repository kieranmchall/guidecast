part of 'database_sqlite.dart';

/// Reserve this store for one serial search owner. Opening the read-only
/// connection is deferred to the first query. Await close before resetting
/// the store, closing its writable handle or replacing its file.
({LibrarySearchIndex index, Future<void> Function() close}) openSearchSession(
  LocalDatabase db,
) {
  if (db is! _SqliteStore) throw DatabaseFailure.invalid;
  db._check();
  if (db._sessionReader != null ||
      (db.search as _SqlSearch)._comparison != null ||
      db.readers.hasActive) {
    throw DatabaseFailure.busy;
  }
  final session = db._sessionReader = _SessionReader(db);
  return (index: _SqlSearch(db, session), close: session.close);
}

final class _SessionReader {
  _SessionReader(this.store);
  final _SqliteStore store;
  _SearchWorker? _worker;
  Future<_TimedPage>? _active;
  Future<void>? _closing;

  void check() {
    if (_closing != null) throw DatabaseFailure.closed;
  }

  Future<_TimedPage> read(_SearchRequest request) {
    check();
    if (_active != null) throw DatabaseFailure.busy;
    return _active = _read(request).whenComplete(() => _active = null);
  }

  Future<_TimedPage> _read(_SearchRequest request) async {
    final worker = _worker ??= _SearchWorker(
      store._path,
      trace: store._onSearchTiming != null,
    );
    try {
      return await worker.read(request);
    } on DatabaseFailure catch (failure) {
      if (failure == DatabaseFailure.storage) {
        // A failed spawn, snapshot or rollback cannot poison the next
        // explicit retry. Always join the failed isolate first.
        _worker = null;
        await worker.close();
      }
      rethrow;
    }
  }

  Future<void> close() => _closing ??= _stop();

  Future<void> _stop() async {
    try {
      try {
        await _active;
      } on DatabaseFailure {
        // The outstanding caller receives its own failure.
      }
      await _worker?.close();
    } finally {
      store._sessionReader = null;
    }
  }
}

// The listener holds just a port and the current reply, never the last
// page. Observe isolate exit immediately, including before the handshake.
final class _SearchWorker {
  _SearchWorker(String path, {required bool trace}) {
    final replies = ReceivePort();
    replies.listen((message) {
      if (message is SendPort) {
        _ready.complete(message);
      } else {
        _reply?.complete(message);
      }
    });
    _exit =
        Future<void>.sync(
          () => _serveSearch(path, replies.sendPort, trace: trace),
        ).then((_) => true, onError: (Object _) => false).whenComplete(() {
          _exited = true;
          replies.close();
          if (!_ready.isCompleted) _ready.complete(null);
          final reply = _reply;
          if (reply != null && !reply.isCompleted) reply.complete(null);
        });
  }

  final _ready = Completer<SendPort?>();
  bool _exited = false;
  late final Future<bool> _exit;
  Completer<Object?>? _reply;

  Future<_TimedPage> read(_SearchRequest request) async {
    final port = await _ready.future;
    if (port == null || _exited) throw DatabaseFailure.storage;
    final reply = _reply = Completer<Object?>();
    try {
      _storage(() => port.send(request));
      final result = await reply.future;
      if (result is DatabaseFailure) throw result;
      if (result is! _TimedPage) throw DatabaseFailure.storage;
      return result;
    } finally {
      _reply = null;
    }
  }

  Future<void> close() async {
    (await _ready.future)?.send(null);
    if (!await _exit) throw DatabaseFailure.storage;
  }
}

// No caller database object or timing callback is captured in the isolate.
Future<void> _serveSearch(
  String path,
  SendPort replies, {
  required bool trace,
}) => Isolate.run(() async {
  final db = _storage(() => sqlite3.open(path, mode: OpenMode.readOnly));
  final requests = ReceivePort();
  try {
    _storage(() {
      db.execute('PRAGMA main.cache_size=-16384');
      if (db.select('PRAGMA main.cache_size').single.values.single != -16384) {
        throw DatabaseFailure.storage;
      }
      db.execute('PRAGMA temp_store=MEMORY');
      db.execute(
        'CREATE TEMP TABLE session_unlocks(kind TEXT,id TEXT,PRIMARY KEY(kind,id))',
      );
      db.createFunction(
        functionName: 'fold_title',
        deterministic: true,
        function: (args) => (args.single as String).toLowerCase(),
      );
      db.execute('PRAGMA query_only=ON');
    });
    replies.send(requests.sendPort);
    await for (final message in requests) {
      if (message == null) return;
      final request = message as _SearchRequest;
      if (request.path != path) throw DatabaseFailure.invalid;
      replies.send(_storage(() => _sessionPage(db, request, trace: trace)));
    }
  } finally {
    requests.close();
    _storage(db.close);
  }
});

Object _sessionPage(
  Database db,
  _SearchRequest request, {
  required bool trace,
}) {
  final entered = trace ? Timeline.now : 0;
  db.execute('BEGIN');
  late LibraryMatches page;
  late int ready, queried;
  try {
    if (request.grants.isNotEmpty) {
      db.execute('PRAGMA query_only=OFF');
      for (final (kind, id) in request.grants) {
        db.execute('INSERT INTO temp.session_unlocks VALUES(?,?)', [kind, id]);
      }
      db.execute('PRAGMA query_only=ON');
    }
    ready = trace ? Timeline.now : 0;
    page = _querySnapshot(db, request.query, request.offsets, request.limit);
    queried = trace ? Timeline.now : 0;
  } on DatabaseFailure catch (failure) {
    return failure;
  } finally {
    // The main file is read-only. Only temporary grants can be written.
    // A failed teardown terminates the worker before any page can escape.
    db.execute('ROLLBACK');
    if (!db.autocommit ||
        db.select('SELECT 1 FROM temp.session_unlocks LIMIT 1').isNotEmpty) {
      throw DatabaseFailure.storage;
    }
  }
  if (!trace) return (page, const <int>[]);
  final released = Timeline.now;
  // Startup is either pre-measured or included in the first dispatch.
  return (page, [entered, entered, ready, queried, released, released]);
}
