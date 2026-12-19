import 'package:fake_async/fake_async.dart';
import 'package:guide_application/guide_application.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:test/test.dart';

class _Store implements GuideRepository {
  _Store(this.clock);
  final DateTime Function() clock;
  @override
  DateTime? lastSuccess;
  int calls = 0;
  bool cancelled = false;
  Object? failure;
  @override
  Future<void> refresh() async {
    calls++;
    if (failure != null) throw failure!;
    lastSuccess = clock();
  }

  List<Programme> listings = [];
  @override
  List<Programme> read(String channel, DateTime from, DateTime until) =>
      listings;
  @override
  void cancel() {
    cancelled = true;
  }
}

void main() {
  for (final failure in [
    GuideFailure.stageBusy,
    GuideFailure.commitBusy,
    GuideFailure.timeout,
  ]) {
    test('$failure retries once, then returns to the daily schedule', () {
      fakeAsync((time) {
        DateTime now() => DateTime.utc(2027).add(time.elapsed);
        final saved = now().subtract(const Duration(days: 2));
        final store = _Store(now)
          ..lastSuccess = saved
          ..failure = failure;
        final job = RefreshGuide(store, now: now);
        job.request();
        job.request(manual: true);
        time.flushMicrotasks();
        expect(store.calls, 1);
        expect(job.status.saved, saved);
        expect(job.status.error, failure);
        expect(job.status.retryAt, now().add(const Duration(minutes: 1)));
        time.elapse(const Duration(seconds: 45));
        job.pause();
        time.elapse(const Duration(seconds: 10));
        job.resume();
        time.elapse(const Duration(seconds: 4));
        expect(store.calls, 1);
        store.failure = null;
        time.elapse(const Duration(seconds: 1));
        expect(store.calls, 2);
        expect(job.status.error, isNull);
        expect(job.status.retryAt, isNull);
        expect(job.status.saved, now());
        time.elapse(const Duration(days: 1));
        expect(store.calls, 3);
        job.dispose();
      });
    });
  }

  test(
    'server minimum survives duplicate manual requests, inactivity and resume',
    () {
      fakeAsync((time) {
        DateTime now() => DateTime.utc(2027).add(time.elapsed);
        final until = now().add(const Duration(hours: 2));
        final store = _Store(now)
          ..failure = GuideRetryAfter(GuideFailure.outage, until);
        final job = RefreshGuide(store, now: now)..request();
        time.flushMicrotasks();
        expect(job.status.retryAt, until);
        job.request(manual: true);
        time.elapse(const Duration(minutes: 119));
        expect(store.calls, 1);
        job.pause();
        time.elapse(const Duration(days: 1));
        expect(store.calls, 1);
        job.resume();
        job.resume();
        time.flushMicrotasks();
        expect(store.calls, 2);
        expect(job.status.retryAt, now().add(const Duration(minutes: 5)));
        job.dispose();
        time.elapse(const Duration(days: 2));
        expect(store.cancelled, isTrue);
        expect(store.calls, 2);
      });
    },
  );

  test('retry exhaustion requires manual action even after resume', () {
    fakeAsync((time) {
      DateTime now() => DateTime.utc(2027).add(time.elapsed);
      final store = _Store(now)..failure = GuideFailure.timeout;
      final job = RefreshGuide(store, now: now)..request();
      time.flushMicrotasks();
      for (final minutes in [1, 5, 15]) {
        expect(job.status.retryAt, now().add(Duration(minutes: minutes)));
        time.elapse(Duration(minutes: minutes));
      }
      expect(job.status.retryAt, isNull);
      expect(job.status.error, GuideFailure.timeout);
      time.elapse(const Duration(days: 2));
      job.resume();
      expect(store.calls, 4);
      store.failure = null;
      job.request(manual: true);
      time.flushMicrotasks();
      expect(store.calls, 5);
      expect(job.status.error, isNull);
      job.dispose();
    });
  });

  for (final failure in GuideFailure.values.where(
    (value) => !value.transient,
  )) {
    test('$failure never enters automatic retry on resume', () {
      fakeAsync((time) {
        DateTime now() => DateTime.utc(2027).add(time.elapsed);
        final store = _Store(now)..failure = failure;
        final job = RefreshGuide(store, now: now)..request();
        time.flushMicrotasks();
        job.pause();
        job.resume();
        time.elapse(const Duration(days: 3));
        expect(store.calls, 1);
        expect(job.status.error, failure);
        expect(job.status.retryAt, isNull);
        if (failure.blocked) {
          job.request(manual: true);
          expect(store.calls, 1);
        }
        job.dispose();
      });
    });
  }

  test(
    'adjusted midnight guide agrees with now and next at a half-open boundary',
    () {
      final midnight = DateTime.utc(2027);
      final raw = midnight.subtract(const Duration(minutes: 30));
      const rule = ScheduleCorrection(
        manual: (feed: ScheduleFeed.extra, id: 'b'),
        automatic: null,
        missing: false,
        provider: 0,
        extra: 60,
        channel: -15,
      );
      final shows = [
        for (final n in [0, 1])
          rule.project(
            ScheduleFeed.extra,
            'Report $n',
            raw.add(Duration(minutes: 30 * n)),
            raw.add(Duration(minutes: 30 * (n + 1))),
          ),
      ];
      final end = midnight.add(const Duration(hours: 2));
      final timeline = scheduleSlots(midnight, end, shows);
      var now = midnight.add(const Duration(minutes: 15));
      final job = RefreshGuide(
        _Store(() => now)..listings = shows,
        now: () => now,
      );
      addTearDown(job.dispose);
      expect(shows.first.start, now);
      expect(job.nowNext('1').now, same(timeline[1].show));
      expect(job.nowNext('1').next, same(timeline[2].show));
      now = midnight.add(const Duration(minutes: 45));
      expect(job.nowNext('1').now, same(timeline[2].show));
      expect(job.current(['1'])['1'], same(timeline[2].show));
    },
  );

  test('list and timeline select the same latest overlapping show', () {
    final now = DateTime.utc(2027);
    final store = _Store(() => now)
      ..listings = [
        Programme(
          'Sport',
          now.subtract(const Duration(hours: 1)),
          now.add(const Duration(hours: 1)),
        ),
        Programme(
          'Highlights',
          now.subtract(const Duration(minutes: 5)),
          now.add(const Duration(minutes: 5)),
        ),
      ];
    final job = RefreshGuide(store, now: () => now);
    addTearDown(job.dispose);
    final slot = scheduleSlots(
      now.subtract(const Duration(hours: 1)),
      now.add(const Duration(hours: 1)),
      store.listings,
    ).singleWhere((s) => s.contains(now));
    expect(slot.show?.title, 'Highlights');
    expect(job.current(['sport'])['sport'], same(slot.show));
    expect(job.nowNext('sport').now, same(slot.show));
    expect(job.nowNext('sport').next?.title, 'Sport');
  });
  test('setup coalesces, active refresh is daily, resume catches up and disposal stops timers', () {
    fakeAsync((async) {
      DateTime clock() => DateTime.utc(2026, 3, 29).add(async.elapsed);
      final store = _Store(clock);
      final job = RefreshGuide(store, now: clock);
      job.request();
      job.request(manual: true);
      async.flushMicrotasks();
      expect(store.calls, 1);
      async.elapse(const Duration(hours: 23));
      job.resume();
      expect(store.calls, 1);
      async.elapse(const Duration(hours: 1));
      expect(store.calls, 2);
      job.pause();
      async.elapse(const Duration(days: 3));
      expect(store.calls, 2);
      job.resume();
      async.flushMicrotasks();
      expect(store.calls, 3);
      job.dispose();
      async.elapse(const Duration(days: 2));
      expect(store.cancelled, isTrue);
      expect(store.calls, 3);
    });
  });
  test(
    'manual failure keeps freshness, rejected credentials never retry',
    () async {
      final now = DateTime.utc(2026, 1, 2);
      final store = _Store(() => now)
        ..lastSuccess = now
        ..failure = GuideFailure.unavailable;
      final job = RefreshGuide(store, now: () => now);
      final states = job.changes.toList();
      await job.request();
      expect(store.calls, 0);
      await job.request(manual: true);
      store.failure = GuideFailure.denied;
      await job.request(manual: true);
      await job.request(manual: true);
      job.dispose();
      expect(store.calls, 2);
      expect((await states).map((v) => v.saved), everyElement(now));
      expect((await states).last.error, GuideFailure.denied);
    },
  );
}
