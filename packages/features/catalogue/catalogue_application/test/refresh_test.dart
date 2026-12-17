import 'dart:async';

import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

class _Source implements CatalogueRepository {
  _Source(this.now);
  final DateTime Function() now;
  final dates = <Shelf, DateTime>{};
  final calls = <Shelf>[];
  Completer<void>? pause;
  bool fail = false;
  bool stopped = false;
  int active = 0;

  @override
  ListingPage read(Shelf shelf, int offset, int limit, {String? group}) =>
      ListingPage(shelf, 0, 0, [], lastSuccess: dates[shelf]);
  @override
  Stream<int> importSection(Shelf shelf) async* {
    expect(active++, 0);
    try {
      calls.add(shelf);
      yield 2;
      await pause?.future;
      if (stopped) throw ImportFailure.cancelled;
      if (fail) throw ImportFailure.storage;
      dates[shelf] = now();
    } finally {
      active--;
    }
  }

  @override
  void cancel() {
    stopped = true;
    if (pause case final gate? when !gate.isCompleted) gate.complete();
  }

  @override
  Stream<void> get changes => const Stream.empty();
}

void main() {
  final epoch = DateTime.utc(2026, 2, 3, 11, 11);
  const day = Duration(days: 1);
  test('retry directly from a terminal progress listener is not lost', () {
    fakeAsync((clock) {
      final source = _Source(() => epoch)..fail = true;
      for (final shelf in Shelf.values) {
        source.dates[shelf] = epoch;
      }
      final refresh = RefreshCatalogue(
        ImportCatalogue(source),
        now: () => epoch,
      );
      final results = <bool>[];
      refresh.progress.listen((event) {
        if (event.failure != null) {
          results.add(false);
          source.fail = false;
          refresh.request(retry: event.shelf);
          refresh.request(retry: event.shelf);
        } else if (event.complete) {
          results.add(true);
        }
      });
      refresh.request(retry: Shelf.movies);
      clock.flushMicrotasks();
      expect(results, [false, true]);
      expect(source.calls, [Shelf.movies, Shelf.movies]);
      refresh.dispose();
    });
  });
  test(
    'launch, elapsed day, resume and manual requests share a serial queue',
    () {
      fakeAsync((clock) {
        var jump = Duration.zero;
        DateTime now() => epoch.add(clock.elapsed).add(jump);
        final source = _Source(now);
        source.dates.addAll({
          Shelf.live: epoch,
          Shelf.movies: epoch.subtract(day),
          Shelf.series: epoch.subtract(const Duration(hours: 23)),
        });
        final refresh = RefreshCatalogue(ImportCatalogue(source), now: now);
        refresh.request();
        clock.flushMicrotasks();
        expect(source.calls, [Shelf.movies]);
        clock.elapse(const Duration(minutes: 59));
        expect(source.calls, [Shelf.movies]);
        clock.elapse(const Duration(minutes: 1));
        expect(source.calls, [Shelf.movies, Shelf.series]);
        source.calls.clear();
        jump = day;
        source.pause = Completer();
        refresh.request();
        clock.flushMicrotasks();
        expect(source.calls, [Shelf.live]);
        refresh.request();
        refresh.request(manual: true);
        refresh.request(retry: Shelf.live);
        source.pause!.complete();
        clock.flushMicrotasks();
        expect(source.calls, Shelf.values);
        refresh.request();
        clock.flushMicrotasks();
        expect(source.calls, Shelf.values);
        refresh.request(manual: true);
        refresh.request(manual: true);
        clock.flushMicrotasks();
        expect(source.calls, [...Shelf.values, ...Shelf.values]);
        refresh.dispose();
        expect(clock.nonPeriodicTimerCount, 0);
      });
    },
  );
  test(
    'failed refresh keeps old date without a hot retry loop and resume retries',
    () {
      fakeAsync((clock) {
        DateTime now() => epoch.add(clock.elapsed);
        final source = _Source(now)..fail = true;
        for (final shelf in Shelf.values) {
          source.dates[shelf] = epoch.subtract(day);
        }
        final refresh = RefreshCatalogue(ImportCatalogue(source), now: now);
        final errors = <ImportFailure>[];
        refresh.progress.listen((e) {
          if (e.failure case final failure?) errors.add(failure);
        });
        refresh.request();
        clock.elapse(const Duration(hours: 12));
        expect(errors, List.filled(3, ImportFailure.storage));
        expect(source.dates.values, everyElement(epoch.subtract(day)));
        source.fail = false;
        refresh.request();
        clock.flushMicrotasks();
        expect(source.dates.values, everyElement(now()));
        clock.elapse(day);
        expect(source.calls.length, 9);
        refresh.dispose();
      });
    },
  );
  test('dispose invalidates the pending request, queued work and alarms', () {
    fakeAsync((clock) {
      final source = _Source(() => epoch)..pause = Completer();
      final refresh = RefreshCatalogue(
        ImportCatalogue(source),
        now: () => epoch,
      );
      refresh.request();
      clock.flushMicrotasks();
      refresh.dispose();
      refresh.request(manual: true);
      clock.elapse(day);
      expect(source.calls, [Shelf.live]);
      expect(source.dates, isEmpty);
      expect(clock.nonPeriodicTimerCount, 0);
    });
  });
}
