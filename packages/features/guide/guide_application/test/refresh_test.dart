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
  GuideFailure? failure;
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
