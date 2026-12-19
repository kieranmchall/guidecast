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
  if (index._comparison != null || db._sessionReader != null) {
    throw DatabaseFailure.busy;
  }
  final start = Timeline.now;
  final replies = ReceivePort();
  final reader = _ComparisonReader(replies);
  index._comparison = reader;
  late int ready, stopping;
  try {
    await Future.wait([
      _serveSearch(
        db._path,
        replies.sendPort,
        trace: true,
      ).whenComplete(replies.close),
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
