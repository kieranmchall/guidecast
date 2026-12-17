import 'dart:async';
import 'dart:collection';

import 'package:database_core/database_core.dart';
import 'package:test/test.dart';

final class MemoryDatabase implements LocalDatabase {
  final _events = StreamController<DatabaseChange>.broadcast();
  final _favourites = <ChannelId>{};
  var _rows = SplayTreeMap<int, ChannelRecord>();
  CatalogueTransaction? _pending;

  void _check() {
    if (_events.isClosed) throw DatabaseFailure.closed;
  }

  @override
  Stream<DatabaseChange> get changes => _events.stream;

  @override
  List<ChannelView> channels(ChannelPage page) {
    _check();
    return List<ChannelView>.unmodifiable(
      _rows.values
          .where(
            (row) =>
                row.id.value > (page.after?.value ?? 0) &&
                (page.group == null || row.group == page.group),
          )
          .take(page.limit)
          .map(
            (row) => (channel: row, favourite: _favourites.contains(row.id)),
          ),
    );
  }

  @override
  CatalogueTransaction beginCatalogue() {
    _check();
    if (_pending != null) throw DatabaseFailure.busy;
    final next = SplayTreeMap<int, ChannelRecord>();
    return _pending = CatalogueTransaction(
      stage: (batch) {
        for (final row in batch.records) {
          if (next.containsKey(row.id.value)) throw DatabaseFailure.invalid;
          next[row.id.value] = row;
        }
      },
      publish: () {
        _rows = next;
        _pending = null;
        _events.add(DatabaseChange.catalogue);
      },
      discard: () {
        next.clear();
        _pending = null;
      },
    );
  }

  @override
  void setFavourite(ChannelId id, {required bool enabled}) {
    _check();
    if (enabled ? _favourites.add(id) : _favourites.remove(id)) {
      _events.add(DatabaseChange.favourites);
    }
  }

  @override
  void reset() {
    _check();
    _pending?.rollback();
    _rows.clear();
    _favourites.clear();
    _events.add(DatabaseChange.reset);
  }

  @override
  void close() {
    if (_events.isClosed) return;
    _pending?.rollback();
    _events.close();
  }
}

void databaseContract(LocalDatabase Function() open) {
  late LocalDatabase db;
  late List<DatabaseChange> events;
  ChannelBatch batch(List<int> ids) => ChannelBatch(
    ids.map(
      (n) => ChannelRecord(
        ChannelId(n),
        ChannelGroupId(n.isEven ? 2 : 1),
        'Channel $n',
      ),
    ),
  );
  List<int> ids([ChannelPage? page]) => db
      .channels(page ?? ChannelPage(limit: 10))
      .map((view) => view.channel.id.value)
      .toList();
  void publish(List<int> values) => db.beginCatalogue()
    ..stage(batch(values))
    ..commit();

  setUp(() {
    db = open();
    addTearDown(db.close);
    events = [];
    final subscription = db.changes.listen(events.add);
    addTearDown(subscription.cancel);
  });

  test('supplementary characters in titles round-trip unchanged', () {
    const title = 'Local 🎬 HD';
    db.beginCatalogue()
      ..stage(
        ChannelBatch([ChannelRecord(ChannelId(1), ChannelGroupId(1), title)]),
      )
      ..commit();
    expect(db.channels(ChannelPage(limit: 1)).single.channel.title, title);
  });

  test(
    'exclusive cursor and bounded group pages have a stable numeric order',
    () {
      publish([10, 3, 5, 2, 1, 4]);
      expect(ids(ChannelPage(limit: 2)), [1, 2]);
      expect(ids(ChannelPage(after: ChannelId(2), limit: 2)), [3, 4]);
      expect(
        ids(
          ChannelPage(group: ChannelGroupId(2), after: ChannelId(2), limit: 2),
        ),
        [4, 10],
      );
      expect(ids(ChannelPage(after: ChannelId(10), limit: 1)), isEmpty);
      expect(ids(ChannelPage(group: ChannelGroupId(9), limit: 1)), isEmpty);
      expect(
        () => db.channels(ChannelPage(limit: 2)).clear(),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'cancel halfway, retry and publish with exactly one change per commit',
    () async {
      publish([1]);
      final partial = db.beginCatalogue()..stage(batch([2, 3]));
      expect(db.beginCatalogue, throwsA(DatabaseFailure.busy));
      expect(ids(), [1]);
      partial.rollback();
      partial.rollback();
      expect(partial.commit, throwsA(DatabaseFailure.finished));
      await Future<void>.delayed(Duration.zero);
      expect(events, [DatabaseChange.catalogue]);
      expect(ids(), [1]);
      final retry = db.beginCatalogue()
        ..stage(batch([2, 3]))
        ..stage(batch([4, 5]));
      expect(ids(), [1]);
      final next = db.changes.first;
      retry.commit();
      expect(await next, DatabaseChange.catalogue);
      expect(ids(), [2, 3, 4, 5]);
      expect(events, [DatabaseChange.catalogue, DatabaseChange.catalogue]);
      expect(retry.commit, throwsA(DatabaseFailure.finished));
    },
  );

  test('a duplicate in a later batch aborts the entire replacement', () async {
    publish([1]);
    final refresh = db.beginCatalogue()..stage(batch([3]));
    expect(
      () => refresh.stage(batch([4, 3])),
      throwsA(DatabaseFailure.invalid),
    );
    expect(refresh.commit, throwsA(DatabaseFailure.finished));
    expect(ids(), [1]);
    publish([7]);
    await Future<void>.delayed(Duration.zero);
    expect(events, [DatabaseChange.catalogue, DatabaseChange.catalogue]);
    expect(ids(), [7]);
  });

  test(
    'favourites survive absence and changes while staging, until reset',
    () async {
      publish([1]);
      final refresh = db.beginCatalogue()..stage(batch([2]));
      db.setFavourite(ChannelId(1), enabled: true);
      db.setFavourite(ChannelId(1), enabled: true);
      refresh.commit();
      publish([1]);
      expect(db.channels(ChannelPage(limit: 1)).single.favourite, isTrue);
      final late = db.beginCatalogue()..stage(batch([9]));
      db.reset();
      expect(late.commit, throwsA(DatabaseFailure.finished));
      expect(ids(), isEmpty);
      db.reset();
      publish([1]);
      expect(db.channels(ChannelPage(limit: 1)).single.favourite, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(events, [
        DatabaseChange.catalogue,
        DatabaseChange.favourites,
        DatabaseChange.catalogue,
        DatabaseChange.catalogue,
        DatabaseChange.reset,
        DatabaseChange.reset,
        DatabaseChange.catalogue,
      ]);
    },
  );

  test(
    'close cancels staging, closes observers and rejects further work',
    () async {
      final done = db.changes.drain<void>();
      final tx = db.beginCatalogue()..stage(batch([3]));
      db.close();
      db.close();
      await done;
      expect(events, isEmpty);
      expect(tx.commit, throwsA(DatabaseFailure.finished));
      expect(db.beginCatalogue, throwsA(DatabaseFailure.closed));
      expect(db.reset, throwsA(DatabaseFailure.closed));
      expect(() => ids(), throwsA(DatabaseFailure.closed));
      expect(
        () => db.setFavourite(ChannelId(1), enabled: true),
        throwsA(DatabaseFailure.closed),
      );
    },
  );
}
