import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:guidecast/home.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';

import 'library_scale_fixture.dart';

/// Explicit opt-in, never run on an existing library. Measure storage and
/// use cases here. The release app supplies separate frame and input timings.
Future<void> main(List<String> args) async {
  if (args.isNotEmpty) {
    if (args.single != '--seed') throw ArgumentError('Expected --seed');
    // The release process reopens this disposable database across launches.
    for (final suffix in ['', '-wal', '-shm', '-journal', '.ready']) {
      if (FileSystemEntity.typeSync(
            '$scaleFileName$suffix',
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound) {
        throw StateError('Seed needs a fresh temporary directory');
      }
    }
    final file = File(scaleFileName)..createSync(exclusive: true);
    final seed = openLocalDatabase(file.absolute.path);
    try {
      await populateScale(seed);
      _verify(seed, refresh: false);
    } finally {
      seed.close();
    }
    File(scaleReadyName).createSync(exclusive: true);
    return;
  }
  final root = Directory.systemTemp.createTempSync('guidecast_scale_');
  final path = '${root.path}/library.sqlite';
  try {
    final seed = openLocalDatabase(path);
    try {
      final clock = Stopwatch()..start();
      await populateScale(seed);
      stdout.writeln('Import ${clock.elapsedMilliseconds} ms');
      _verify(seed, refresh: false);
    } finally {
      seed.close();
    }
    stdout.writeln('SQLite bytes ${File(path).lengthSync()}');
    final warm = _Timings('Reopen and read Home');
    for (var i = 0; i < 5; i++) {
      final clock = Stopwatch()..start();
      final db = openLocalDatabase(path);
      try {
        final home = homeFeed(db, (_) => true).read();
        warm.record(clock);
        if (home.failures.isNotEmpty || home.shelves.isEmpty) {
          throw StateError('Home failed');
        }
      } finally {
        db.close();
      }
    }
    warm.report();
    final db = openLocalDatabase(path);
    try {
      await _measure(db, refresh: false);
      await _measure(db, refresh: true);
      _verify(db, refresh: true);
    } finally {
      db.close();
    }
    stdout.writeln('Process peak RSS bytes ${ProcessInfo.maxRss}');
  } finally {
    root.deleteSync(recursive: true);
  }
}

void _verify(LocalDatabase db, {required bool refresh}) {
  for (final entry in scaleCounts.entries) {
    final tail = db.listings(
      LibraryPage(entry.key, limit: 2, offset: entry.value - 1),
    );
    if (db.count(entry.key) != entry.value ||
        tail.single.id != '${entry.value}' ||
        tail.single.title.endsWith(' new') != refresh) {
      throw StateError('Wrong catalogue count, order or snapshot');
    }
    stdout.writeln('${entry.key.name} ${entry.value}');
  }
  final start = scaleNow.subtract(const Duration(days: 1));
  final end = scaleNow.add(const Duration(days: 1));
  var total = 0;
  for (var id = 1; id <= scaleCounts[LibraryKind.live]!; id++) {
    final slots = db.programmes(
      GuideWindow(
        GuideSource.provider,
        's$id',
        start,
        end,
        limit: scaleSlots + 1,
      ),
    );
    if (slots.length != scaleSlots ||
        slots.last.title.endsWith(' new') != refresh) {
      throw StateError('Wrong guide count or snapshot');
    }
    total += slots.length;
  }
  stdout.writeln('programmes $total');
}

Future<void> _measure(LocalDatabase db, {required bool refresh}) async {
  final search = StoredSearch(db);
  final guideTimes = _Timings('Visible two-hour station window');
  final queryTimes = _Timings('First search page including access checks');
  final overlap = _Timings('Search started during refresh');
  final clock = Stopwatch()..start();
  var running = refresh;
  var invalidations = 0;
  final update = refresh
      ? populateScale(db, refresh: true).whenComplete(() {
          running = false;
          stdout.writeln('Refresh ${clock.elapsedMilliseconds} ms');
        })
      : Future<void>.value();
  // Observe errors immediately even if publication fails during a search.
  await Future.wait([
    update,
    () async {
      for (var i = 0; i < 100; i++) {
        final id = 1 + i * 199;
        final sample = Stopwatch()..start();
        final guide = db.programmes(
          GuideWindow(
            GuideSource.provider,
            's$id',
            scaleNow,
            scaleNow.add(const Duration(hours: 2)),
          ),
        );
        guideTimes.record(sample);
        if (guide.length != 5) throw StateError('Wrong visible guide');
        final number = (id * scaleSlots).toString().padLeft(6, '0');
        final query = switch (i % 5) {
          0 => SearchQuery('programme $number'),
          1 => SearchQuery('movie 100000'),
          2 => SearchQuery('programme', offset: SearchQuery.limit),
          3 => SearchQuery('absent'),
          _ => SearchQuery('channel 020000'),
        };
        final during = running;
        sample.reset();
        while (true) {
          try {
            final page = await search.read(query).first;
            if (!page.visible ||
                page.hits.length != [1, 1, SearchQuery.limit, 0, 1][i % 5] ||
                !page.hits.every(search.allows) ||
                (i % 5 == 2 &&
                    (!page.more ||
                        !page.hits.first.title.startsWith(
                          'Programme 000007',
                        )))) {
              throw StateError('Unexpected search page');
            }
            break;
          } on SearchFailure catch (error) {
            // Each publication invalidates an in-flight snapshot. Charge the
            // discarded work and retry to the same input, never drop a sample.
            if (error != SearchFailure.finished ||
                !refresh ||
                ++invalidations > 4)
              rethrow;
          }
        }
        queryTimes.record(sample);
        if (during) overlap.record(sample);
      }
    }(),
  ]);
  guideTimes.report();
  queryTimes.report();
  if (refresh) {
    overlap.report();
    stdout.writeln('Snapshot invalidations $invalidations');
  }
}

class _Timings {
  _Timings(this.label);
  final String label;
  final _samples = <int>[];

  void record(Stopwatch clock) => _samples.add(clock.elapsedMicroseconds);

  void report() {
    _samples.sort();
    String ms(double p) =>
        (_samples[(_samples.length * p).ceil() - 1] / 1000).toStringAsFixed(2);
    stdout.writeln(
      '$label n=${_samples.length} median=${ms(0.5)} p95=${ms(0.95)} max=${ms(1)} ms',
    );
  }
}
