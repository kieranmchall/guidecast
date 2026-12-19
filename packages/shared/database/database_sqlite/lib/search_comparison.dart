part of 'database_sqlite.dart';

/// Only for the disposable AOT search comparison. The caller owns the
/// database and must await the scope before reset, close or file replacement.
/// Shipping callers don't supply a timing sink or opt in to this scope.
Future<({int startupUs, int shutdownUs, int attempts})> compareCachedSearch(
  LocalDatabase db,
  Future<void> Function() run,
) async {
  if (db is! _SqliteStore || db._onSearchTiming == null) {
    throw DatabaseFailure.invalid;
  }
  db._check();
  final index = db.search as _SqlSearch;
  if (index._comparison != null) throw DatabaseFailure.busy;
  final start = Timeline.now;
  final replies = ReceivePort();
  final reader = _ComparisonReader(replies);
  index._comparison = reader;
  late int ready, stopping;
  try {
    await Future.wait([
      _serveComparison(db._path, replies.sendPort).whenComplete(replies.close),
      () async {
        final requests = await reader.start();
        try {
          ready = Timeline.now;
          await run();
        } finally {
          stopping = Timeline.now;
          reader.stop();
          requests.send(null);
        }
      }(),
    ]);
  } finally {
    index._comparison = null;
    await reader.messages.cancel();
    replies.close();
  }
  return (
    startupUs: ready - start,
    shutdownUs: Timeline.now - stopping,
    attempts: reader.attempts,
  );
}

typedef _TimedPage = (LibraryMatches, List<int>);

// Only one outstanding search. Never buffer additional grants or pages.
// A closed port unblocks the caller if the worker fails before replying.
final class _ComparisonReader {
  _ComparisonReader(ReceivePort replies) : messages = StreamIterator(replies);
  final StreamIterator<dynamic> messages;
  SendPort? _requests;
  bool _busy = false;
  int attempts = 0;

  Future<SendPort> start() async {
    if (!await messages.moveNext()) throw DatabaseFailure.storage;
    final port = messages.current as SendPort;
    _requests = port;
    return port;
  }

  void stop() => _requests = null;

  Future<_TimedPage> read(_SearchRequest request) async {
    final requests = _requests;
    if (_busy || requests == null) throw DatabaseFailure.busy;
    _busy = true;
    try {
      requests.send(request);
      attempts++;
      final received = await messages.moveNext();
      // A callback that exits early must not deliver a page after shutdown.
      if (_requests == null) throw DatabaseFailure.finished;
      if (!received) throw DatabaseFailure.storage;
      final message = messages.current;
      if (message is DatabaseFailure) throw message;
      return message as _TimedPage;
    } finally {
      _busy = false;
    }
  }
}

// No caller database object or timing callback is captured in the isolate.
Future<void> _serveComparison(String path, SendPort replies) =>
    Isolate.run(() async {
      final db = _storage(() => sqlite3.open(path, mode: OpenMode.readOnly));
      final requests = ReceivePort();
      try {
        _storage(() {
          db.execute('PRAGMA main.cache_size=-16384');
          if (db.select('PRAGMA main.cache_size').single.values.single !=
              -16384) {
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
          replies.send(_storage(() => _comparisonPage(db, request)));
        }
      } finally {
        requests.close();
        _storage(db.close);
      }
    });

Object _comparisonPage(Database db, _SearchRequest request) {
  final entered = Timeline.now;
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
    ready = Timeline.now;
    page = _querySnapshot(db, request.query, request.offsets, request.limit);
    queried = Timeline.now;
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
  final released = Timeline.now;
  // The actual open and close are charged once to the surrounding scope.
  return (page, [entered, entered, ready, queried, released, released]);
}
