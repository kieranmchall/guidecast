import 'dart:typed_data';

import 'package:guide_application/guide_application.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:test/test.dart';

final start = DateTime.utc(2026, 12, 31, 23, 50);

class _Source implements ScheduleSource {
  @override
  GuideFailure? readFailure;
  _Source([this.listings]);
  final List<Programme>? listings;
  int calls = 0;
  @override
  bool hasEarlier(String id, DateTime before) =>
      id == '0' && start.subtract(const Duration(hours: 1)).isBefore(before);
  String? group;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  List<GuideChannel> readWindow(
    String? filter,
    int offset,
    int limit,
    DateTime from,
    DateTime until,
  ) {
    group = filter;
    calls++;
    expect(limit, lessThanOrEqualTo(5));
    expect(until.difference(from), const Duration(hours: 2));
    return [
      for (var i = offset; i < offset + limit && i < 20000; i++)
        (
          id: '$i',
          label: 'Station $i',
          quality: null,
          slots: scheduleSlots(
            from,
            until,
            listings ??
                [
                  if (i.isEven)
                    Programme(
                      'Late',
                      start.subtract(const Duration(hours: 1)),
                      start.add(const Duration(minutes: 10)),
                    ),
                  if (i.isOdd)
                    Programme(
                      'Morning',
                      start.add(const Duration(minutes: 5)),
                      start.add(const Duration(hours: 1)),
                    ),
                ],
          ),
        ),
    ];
  }

  @override
  Future<Uint8List?> logo(String id) async => null;
  @override
  void cancelLogos() {}
}

void main() {
  test(
    'a reveal publishes one exact destination even within a group',
    () async {
      final source = _Source();
      final window = WatchGuideWindow(source, now: () => start);
      addTearDown(window.dispose);
      final visits = <String?>[];
      final sub = window.groupChanges.listen((_) {
        visits.add(window.read().channel);
      });
      addTearDown(sub.cancel);
      for (final index in [15000, 19999]) {
        window.revealInGroup('coast', '$index', index, start);
        expect(window.selectedChannel, '$index');
        await Future<void>.delayed(Duration.zero);
        expect(source.group, 'coast');
      }
      expect(visits, ['15000', '19999']);
    },
  );

  test(
    'a shortcut starts in the selected group at the actual viewport size',
    () {
      final source = _Source();
      final window = WatchGuideWindow(source, now: () => start);
      addTearDown(window.dispose);
      window.selectGroup('saved');
      window.startAt('15000', start, index: 15000);
      window.resize(3, null);
      expect(source.calls, 0);
      final view = window.read();
      expect(source.group, 'saved');
      expect(source.calls, 1);
      expect(view.channel, '15000');
      expect(view.channels.map((c) => c.id), ['14999', '15000', '15001']);
      window.selectGroup('other');
      expect(window.read().channel, '0');
    },
  );

  test('an initial slot does not read eagerly or change ordinary re-entry', () {
    final source = _Source();
    final window = WatchGuideWindow(source, now: () => start);
    addTearDown(window.dispose);
    final later = start.add(const Duration(minutes: 20));
    window.startAt('1', later);
    expect(source.calls, 0);
    final view = window.read();
    expect(view.anchor, later);
    expect(view.selected?.show?.title, 'Morning');
    window.returnToNow();
    expect(window.read().anchor, start);
  });
  test('a gap crossing midnight stops at now before handing off focus', () {
    final next = DateTime.utc(2027);
    final source = _Source([
      Programme('New year', next, next.add(const Duration(hours: 1))),
    ]);
    final window = WatchGuideWindow(source, now: () => start);
    addTearDown(window.dispose);
    var view = window.point('1', next);
    expect(view.selected?.show?.title, 'New year');
    view = window.stepBack(view)!;
    expect(view.anchor, start);
    expect(view.channel, '1');
    expect(view.selected?.show, isNull);
    expect(view.live, isTrue);
    expect(window.stepBack(view), isNull);
    expect(window.read().anchor, start);
  });

  test('short Back across empty windows stops in the live gap', () {
    final window = WatchGuideWindow(_Source([]), now: () => start);
    addTearDown(window.dispose);
    final future = window.point('1', start.add(const Duration(hours: 2)));
    final earlier = window.stepBack(future)!;
    expect(earlier.anchor.isBefore(future.anchor), isTrue);
    expect(earlier.anchor.isBefore(start), isFalse);
    final current = window.stepBack(earlier)!;
    expect(current.live, isTrue);
    expect(current.anchor, start);
    expect(current.channel, '1');
    expect(window.stepBack(current), isNull);
    expect(window.read().anchor, current.anchor);
  });

  test('short Back uses the release clock at an exact programme boundary', () {
    var now = start;
    final window = WatchGuideWindow(_Source(), now: () => now);
    addTearDown(window.dispose);
    final view = window.move(window.read(), GuideDirection.later);
    expect(view.live, isFalse);
    now = view.anchor;
    expect(window.stepBack(view), isNull);
    expect(window.read().anchor, now);
  });

  test(
    'clipped future shows step to the current long programme in one press',
    () {
      final boundary = start.add(const Duration(hours: 3));
      final source = _Source([
        Programme('Live', start.subtract(const Duration(hours: 1)), boundary),
        Programme('Later', boundary, boundary.add(const Duration(hours: 5))),
      ]);
      final window = WatchGuideWindow(source, now: () => start);
      addTearDown(window.dispose);
      for (final offset in [Duration.zero, const Duration(hours: 2)]) {
        final later = window.point('1', boundary.add(offset));
        expect(later.from.isAfter(start), isTrue);
        expect(later.selected?.show?.title, 'Later');
        final live = window.stepBack(later)!;
        expect(live.selected?.show?.title, 'Live');
        expect(live.anchor, start);
        expect(live.live, isTrue);
        expect(window.stepBack(live), isNull);
      }
    },
  );

  test('a resumed show across the left edge does not hide interruptions', () {
    DateTime at(int minutes) => DateTime.utc(2027, 1, 1, 20, minutes);
    final source = _Source([
      Programme('A', at(-60), at(90)),
      Programme('B', at(0), at(30)),
      Programme('D', at(30), at(45)),
      Programme('C', at(90), at(120)),
    ]);
    final window = WatchGuideWindow(source, now: () => at(15));
    addTearDown(window.dispose);
    var view = window.read();
    for (final title in ['D', 'A', 'C']) {
      view = window.move(view, GuideDirection.later);
      expect(view.selected?.show?.title, title);
    }
    expect(view.from, at(60));
    for (final title in ['A', 'D', 'B']) {
      view = window.stepBack(view)!;
      expect(view.selected?.show?.title, title);
      expect(view.channel, '0');
    }
    expect(view.anchor, at(15));
    expect(window.stepBack(view), isNull);
  });

  test('a resumed first cell can start at an exact window boundary', () {
    DateTime at(int minutes) => DateTime.utc(2027, 1, 1, 20, minutes);
    final source = _Source([
      Programme('C', at(0), at(20)),
      Programme('A', at(20), at(120)),
      Programme('B', at(30), at(60)),
    ]);
    final window = WatchGuideWindow(source, now: () => at(15));
    addTearDown(window.dispose);
    var view = window.read();
    for (final title in ['A', 'B', 'A', 'A']) {
      view = window.move(view, GuideDirection.later);
      expect(view.selected?.show?.title, title);
    }
    expect(view.from, at(60));
    for (final title in ['B', 'A', 'C']) {
      view = window.stepBack(view)!;
      expect(view.selected?.show?.title, title);
    }
    expect(view.anchor, at(15));
    expect(window.stepBack(view), isNull);
  });

  test('a very long show bounds work and keeps unknown windows reachable', () {
    final end = start.add(const Duration(days: 7));
    final source = _Source([Programme('Marathon', start, end)]);
    final window = WatchGuideWindow(source, now: () => start);
    addTearDown(window.dispose);
    final later = window.point('0', end);
    source.calls = 0;
    final previous = window.stepBack(later)!;
    expect(previous.selected?.show?.title, 'Marathon');
    expect(previous.anchor.isBefore(later.anchor), isTrue);
    expect(previous.anchor.isAfter(start), isTrue);
    expect(source.calls, lessThanOrEqualTo(3));
  });

  test('held Back stops at the first interval and in an empty gap', () {
    final source = _Source();
    final window = WatchGuideWindow(source, now: () => start);
    addTearDown(window.dispose);
    var view = window.read();
    expect(window.canMoveEarlier(view), isTrue);
    view = window.move(view, GuideDirection.earlier);
    expect(window.canMoveEarlier(view), isFalse);
    view = window.move(view, GuideDirection.down);
    expect(view.selected?.show, isNull);
    expect(window.canMoveEarlier(view), isFalse);
    final previous = window.move(view, GuideDirection.earlier);
    expect(previous.anchor.isBefore(view.anchor), isTrue);
  });
  test(
    'retain instant across uneven rows and midnight, now and focus restoration',
    () {
      final source = _Source();
      final guide = WatchGuideWindow(source, now: () => start);
      addTearDown(guide.dispose);
      var view = guide.read();
      expect(view.live, isTrue);
      expect(view.selected?.show?.title, 'Late');
      view = guide.move(view, GuideDirection.later);
      expect(view.anchor, DateTime.utc(2027));
      expect(view.live, isFalse);
      view = guide.move(view, GuideDirection.down);
      expect(view.selected?.show?.title, 'Morning');
      expect(view.anchor, DateTime.utc(2027));
      for (var i = 0; i < 100; i++) {
        view = guide.move(view, GuideDirection.down);
      }
      expect(view.channel, '101');
      expect(view.anchor, DateTime.utc(2027));
      expect(guide.read().channel, '101');
      view = guide.move(view, GuideDirection.now);
      expect(view.anchor, start);
      expect(view.selected?.show, isNull);
      expect(view.live, isTrue);
      guide.selectGroup('news');
      expect(guide.read().channel, '0');
      expect(source.group, 'news');
      expect(source.calls, lessThan(210));
    },
  );
}
