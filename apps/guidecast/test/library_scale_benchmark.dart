import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:guidecast/home.dart';
import 'package:guidecast/windows_search.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';

import 'library_scale_diagnostics.dart';
import 'library_scale_fixture.dart';

/// Explicit opt-in, never run on an existing library. Measure storage and
/// use cases here. The release app supplies separate frame and input timings.
Future<void> main(List<String> args) async {
  final cached = args.length == 1 && args.single == '--cached-search-samples';
  final windows = args.length == 1 && args.single == '--windows-search-samples';
  final trace =
      windows ||
      cached ||
      args.length == 1 && args.single == '--search-samples';
  if (args.isNotEmpty && !trace) {
    if (args.length != 1 || args.single != '--seed') {
      throw ArgumentError(
        'Expected --seed, --search-samples, --windows-search-samples or --cached-search-samples',
      );
    }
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
  try {
    await _benchmark(cached: cached, windows: windows, trace: trace);
  } catch (error) {
    if (!trace) rethrow;
    stderr.writeln('scale-cause ${scaleCause(error)}');
    exitCode = 1;
  }
}

Future<void> _benchmark({
  required bool cached,
  required bool windows,
  required bool trace,
}) async {
  void stage(ScalePhase phase) {
    if (trace) stderr.writeln('scale-phase ${phase.name}');
  }

  stage(ScalePhase.populate);
  final root = Directory.systemTemp.createTempSync('guidecast_scale_');
  final path = '${root.path}/library.sqlite';
  try {
    final seed = openLocalDatabase(path);
    try {
      final clock = Stopwatch()..start();
      await populateScale(seed);
      stdout.writeln('Import ${clock.elapsedMilliseconds} ms');
      stage(ScalePhase.verifySeed);
      _verify(seed, refresh: false);
    } finally {
      seed.close();
    }
    stdout.writeln('SQLite bytes ${File(path).lengthSync()}');
    stage(ScalePhase.home);
    final warm = _Timings('Reopen and read Home');
    for (var i = 0; i < 5; i++) {
      final clock = Stopwatch()..start();
      final db = openLocalDatabase(path);
      try {
        final home = homeFeed(db, (_) => true).read();
        warm.record(clock);
        if (home.failures.isNotEmpty || home.shelves.isEmpty) {
          throw ScaleCheck.home;
        }
      } finally {
        db.close();
      }
    }
    warm.report();
    stage(ScalePhase.open);
    final snapshots = trace ? <SearchSnapshotTiming>[] : null;
    final writers = trace ? <PublicationTiming>[] : null;
    final db = openLocalDatabase(
      path,
      onSearchTiming: snapshots?.add,
      onPublicationTiming: writers?.add,
    );
    try {
      // Production starts its worker lazily. The first input includes startup.
      final session = windows ? windowsSearch(db) : null;
      Future<void> series() async {
        stage(ScalePhase.baseline);
        await _measure(
          db,
          _Phase.baseline,
          session: session,
          snapshots: snapshots,
        );
        stage(ScalePhase.refresh);
        await _measure(
          db,
          _Phase.refresh,
          session: session,
          snapshots: snapshots,
          writers: writers,
        );
        // The concurrent series may end before the refreshed guide is visible.
        // Read again immediately, before _verify warms every station window.
        if (trace) {
          stage(ScalePhase.postRefresh);
          stdout.writeln('Post-refresh search series');
          await _measure(
            db,
            _Phase.postRefresh,
            session: session,
            snapshots: snapshots,
          );
        }
        if (cached) stage(ScalePhase.readerShutdown);
      }

      if (cached) {
        stage(ScalePhase.readerStartup);
        final reader = await compareCachedSearch(db, series);
        stdout.writeln(
          'Cached reader kib=16384 attempts=${reader.attempts} '
          'startup_us=${reader.startupUs} shutdown_us=${reader.shutdownUs}',
        );
      } else if (session != null) {
        final shutdown = await runWindowsSeries(series, session.retire, stage);
        stdout.writeln('Windows reader shutdown_us=$shutdown');
      } else {
        await series();
      }
      stage(ScalePhase.verifyRefresh);
      _verify(db, refresh: true);
      stage(ScalePhase.close);
    } finally {
      db.close();
    }
    stdout.writeln('Process peak RSS bytes ${ProcessInfo.maxRss}');
    stage(ScalePhase.cleanup);
  } finally {
    root.deleteSync(recursive: true);
  }
}

/// Retiring after a failed series must not relabel the failing operation.
/// A failure in retirement itself belongs to the shutdown phase.
Future<int> runWindowsSeries(
  Future<void> Function() series,
  Future<void> Function() retire,
  void Function(ScalePhase) stage,
) async {
  late int shutdown;
  try {
    await series();
    stage(ScalePhase.readerShutdown);
  } finally {
    final start = Timeline.now;
    try {
      await retire();
    } catch (_) {
      stage(ScalePhase.readerShutdown);
      rethrow;
    }
    shutdown = Timeline.now - start;
  }
  return shutdown;
}

void _verify(LocalDatabase db, {required bool refresh}) {
  for (final entry in scaleCounts.entries) {
    final tail = db.listings(
      LibraryPage(entry.key, limit: 2, offset: entry.value - 1),
    );
    if (db.count(entry.key) != entry.value ||
        tail.single.id != '${entry.value}' ||
        tail.single.title.endsWith(' new') != refresh) {
      throw ScaleCheck.catalogue;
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
      throw ScaleCheck.guide;
    }
    total += slots.length;
  }
  stdout.writeln('programmes $total');
}

enum _Phase { baseline, refresh, postRefresh }

/// Only the synthetic refresh replaces an entire section at a known time,
/// keeping IDs and slots fixed. Read the committed marker before dispatch.
final class ScalePageCheck {
  ScalePageCheck(this._db, this._index, {required bool refresh}) {
    if (refresh) _before = _generation();
  }

  final LocalDatabase _db;
  final int _index;
  (DateTime?, DateTime?)? _before;

  // A programme depends on both the guide title and the channel title.
  (DateTime?, DateTime?) _generation() => switch (_index % 5) {
    0 || 2 => (
      _db.guideSuccess(GuideSource.provider),
      _db.lastSuccess(LibraryKind.live),
    ),
    1 => (_db.lastSuccess(LibraryKind.movies), null),
    3 => (null, null),
    _ => (_db.lastSuccess(LibraryKind.live), null),
  };

  // Reconstruct the exact row independently of the database. A similarly
  // named or accessible replacement for another result cannot justify retry.
  SearchHit _expected(int offset, bool newTitle, bool newChannel) {
    final group = _index % 5;
    final (kind, label, id) = switch (group) {
      0 => (SearchKind.programme, 'Programme', 1 + _index * 199),
      1 => (SearchKind.movie, 'Movie', 100000),
      2 => (SearchKind.programme, 'Programme', 1),
      _ => (SearchKind.channel, 'Channel', 20000),
    };
    final programme = kind == SearchKind.programme;
    final slot = group == 2 ? SearchQuery.limit + offset : scaleSlots - 1;
    final number = programme ? (id - 1) * scaleSlots + slot + 1 : id;
    final start = scaleGuideStart.add(Duration(minutes: slot * 30));
    return (
      kind: kind,
      id: '$id',
      title:
          '$label ${number.toString().padLeft(6, '0')}${newTitle ? ' new' : ''}',
      channel: programme
          ? 'Channel ${id.toString().padLeft(6, '0')}${newChannel ? ' new' : ''}'
          : null,
      start: programme ? start : null,
      slot: programme
          ? (
              source: GuideSource.provider.name,
              station: 's$id',
              from: start,
              until: start.add(const Duration(minutes: 30)),
            )
          : null,
    );
  }

  /// False discards a proven superseded page. A malformed page or an
  /// unexplained denial still fails the series, even during publication.
  bool validate(
    SearchPage page,
    SearchSource search, {
    required bool postRefresh,
  }) {
    final group = _index % 5;
    if (!page.visible ||
        page.hits.length != [1, 1, SearchQuery.limit, 0, 1][group] ||
        page.more != (group == 2) ||
        (group == 2 &&
            (page.continued.length != 1 ||
                !page.continued.contains(SearchKind.programme) ||
                !page.hits.first.title.startsWith('Programme 000007')))) {
      throw ScaleCheck.searchMalformed;
    }
    if (page.hits.isEmpty) return true;
    final first = page.hits.first;
    final newTitle = first.title.endsWith(' new');
    final newChannel = first.channel?.endsWith(' new') ?? false;
    for (final (offset, hit) in page.hits.indexed) {
      if (hit != _expected(offset, newTitle, newChannel)) {
        throw ScaleCheck.searchMalformed;
      }
    }
    if (postRefresh &&
        !page.hits.every(
          (hit) =>
              hit.title.endsWith(' new') &&
              (hit.channel == null || hit.channel!.endsWith(' new')),
        )) {
      throw ScaleCheck.searchPostRefreshTitle;
    }
    if (page.hits.every(search.allows)) return true;
    final before = _before;
    if (before == null || postRefresh) throw ScaleCheck.searchAccessDenied;

    // A writer can commit before its notification reaches this isolate.
    // Require the precise seed-to-refresh transition for the rejected hits.
    // Recheck every replacement with unchanged identity and programme slot.
    final after = _generation();
    final title = before.$1 == scaleSeedTime && after.$1 == scaleNow;
    final channel = before.$2 == scaleSeedTime && after.$2 == scaleNow;
    if (!title && !channel) throw ScaleCheck.searchAccessDenied;
    if ((title && newTitle) || (channel && newChannel)) {
      throw ScaleCheck.searchAccessDenied;
    }
    for (var offset = 0; offset < page.hits.length; offset++) {
      if (!search.allows(
        _expected(offset, title || newTitle, channel || newChannel),
      )) {
        throw ScaleCheck.searchReplacementRejected;
      }
    }
    return false;
  }
}

Future<void> _measure(
  LocalDatabase db,
  _Phase phase, {
  required StoredSearch? session,
  required List<SearchSnapshotTiming>? snapshots,
  List<PublicationTiming>? writers,
}) async {
  final refresh = phase == _Phase.refresh;
  final search = session ?? StoredSearch(db);
  final guideTimes = _Timings('Visible two-hour station window');
  final queryTimes = _Timings('First search page including access checks');
  final overlap = _Timings('Search started during refresh');
  // Use the VM's monotonic clock shared by the caller and worker. Only
  // series-relative offsets leave the benchmark process.
  final origin = Timeline.now;
  int elapsed() => Timeline.now - origin;
  final publications = <int>[];
  final samples = <List<int>>[];
  var running = refresh;
  var invalidations = 0;
  Completer<void>? publishing;
  void publicationBoundary() {
    publications.add(elapsed());
    if (publishing case final pending?) {
      pending.complete();
      publishing = null;
    } else {
      publishing = Completer<void>();
    }
  }

  final update = refresh
      ? populateScale(
          db,
          refresh: true,
          publicationBoundary: publicationBoundary,
        ).whenComplete(() {
          publishing?.complete();
          running = false;
          stdout.writeln('Refresh ${elapsed() ~/ 1000} ms');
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
        if (guide.length != 5) throw ScaleCheck.visibleGuide;
        final number = (id * scaleSlots).toString().padLeft(6, '0');
        final query = switch (i % 5) {
          0 => SearchQuery('programme $number'),
          1 => SearchQuery('movie 100000'),
          2 => SearchQuery('programme', offset: SearchQuery.limit),
          3 => SearchQuery('absent'),
          _ => SearchQuery('channel 020000'),
        };
        final during = running;
        // One monotonic clock includes retries and locates publication
        // boundaries without touching provider data or logging during a read.
        final start = elapsed();
        final times = [i + 1, start];
        var attempt = start;
        late int received;
        while (true) {
          try {
            final check = ScalePageCheck(db, i, refresh: refresh);
            final page = await search.read(query).first;
            received = elapsed();
            if (!check.validate(
              page,
              search,
              postRefresh: phase == _Phase.postRefresh,
            )) {
              // Don't let the same writer's delayed drain invalidate the retry.
              // Charge its acknowledgement and the rejected checks to this input.
              await publishing?.future;
              throw SearchFailure.finished;
            }
            break;
          } on SearchFailure catch (error) {
            // Each publication invalidates an in-flight snapshot. Charge the
            // discarded work and retry to the same input, never drop a sample.
            if (error != SearchFailure.finished ||
                !refresh ||
                ++invalidations > 4)
              rethrow;
            final retry = elapsed();
            times.add(retry - attempt);
            attempt = retry;
          }
        }
        final end = elapsed();
        samples.add(
          times
            ..add(received - attempt)
            ..add(end - received),
        );
        queryTimes.recordUs(end - start);
        if (during) overlap.recordUs(end - start);
      }
    }(),
  ]);
  guideTimes.report();
  queryTimes.report();
  if (refresh) {
    if (overlap._samples.isEmpty) throw ScaleCheck.noOverlap;
    overlap.report();
    stdout.writeln('Snapshot invalidations $invalidations');
  }
  if (snapshots == null) return;
  if (snapshots.length != samples.length + invalidations) {
    throw ScaleCheck.snapshotTimings;
  }
  if (refresh) {
    stdout.writeln('Publications us ${publications.join(' ')}');
    for (final (index, timing) in writers!.indexed) {
      final marks = [
        timing.committing,
        timing.committed,
        if (timing.drain case (final start, final end)) ...[start, end],
        if (timing.passive case (final start, final end)) ...[start, end],
        timing.closing,
        timing.closed,
      ];
      final mode = timing.passive != null ? 'passive' : 'none';
      stdout.writeln(
        'Writer us ${index + 1} $mode ${marks.map((mark) => mark - origin).join(' ')}',
      );
    }
  }
  // Ordinal, start, all read attempts, then page validation and access checks.
  var index = 0;
  for (final times in samples) {
    stdout.writeln('Search us ${times.join(' ')}');
    for (var attempt = 1; attempt <= times.length - 3; attempt++) {
      final t = snapshots[index++];
      final marks = [
        t.start,
        t.sent,
        t.entered,
        t.opened,
        t.ready,
        t.queried,
        t.ended,
        t.closed,
        t.received,
      ];
      stdout.writeln(
        'Snapshot us ${times.first} $attempt ${marks.map((mark) => mark - origin).join(' ')}',
      );
    }
  }
  snapshots.clear();
}

class _Timings {
  _Timings(this.label);
  final String label;
  final _samples = <int>[];

  void record(Stopwatch clock) => recordUs(clock.elapsedMicroseconds);
  void recordUs(int value) => _samples.add(value);

  void report() {
    _samples.sort();
    String ms(double p) =>
        (_samples[(_samples.length * p).ceil() - 1] / 1000).toStringAsFixed(2);
    stdout.writeln(
      '$label n=${_samples.length} median=${ms(0.5)} p95=${ms(0.95)} max=${ms(1)} ms',
    );
  }
}
