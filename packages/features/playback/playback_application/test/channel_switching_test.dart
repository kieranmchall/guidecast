import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

final class _Directory implements ChannelDirectory {
  final order = ['B', 'hidden', 'A', 'D', 'C'];
  final restricted = {'hidden'};
  final now = DateTime.utc(2026);
  final queried = <String>[];
  List<String> get visible =>
      order.where((id) => !restricted.contains(id)).toList();

  @override
  LiveChannel? adjacent(String id, {required bool forward}) {
    final rows = visible;
    final index = rows.indexOf(id);
    final next = forward
        ? index + 1
        : index < 0
        ? rows.length - 1
        : index - 1;
    return next < 0 || next >= rows.length ? null : accessible(rows[next]);
  }

  @override
  LiveChannel? inGroup(String id) =>
      visible.contains(id) ? accessible(id) : null;

  @override
  LiveChannel? accessible(String id) =>
      restricted.contains(id) ? null : LiveChannel(id, label: 'Channel $id');

  @override
  ChannelProgrammes programmes(String id) {
    queried.add(id);
    return (
      current: 'Now',
      next: 'Next',
      start: now,
      end: now.add(const Duration(hours: 1)),
    );
  }
}

final class _Feed implements LiveTransport {
  @override
  TrackResult selectTrack(PlaybackTrack choice) => fail('Unexpected selection');
  @override
  PlaybackInformation? get information => null;
  @override
  LiveIncompatibility? get incompatibility => null;
  final channels = <String>[];
  final streams = <StreamController<LiveEvent>>[];
  bool active = false;
  @override
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format) {
    expect(active, isFalse);
    active = true;
    channels.add(channel.id);
    streams.add(StreamController<LiveEvent>(sync: true));
    return streams.last.stream;
  }

  @override
  void stop() => active = false;
  void send(LiveEvent event) => streams.last.add(event);
}

void main() {
  late PlaybackSession session;
  late ChannelSwitching controls;
  late _Directory directory;
  late _Feed feed;
  late DateTime now;
  setUp(() {
    directory = _Directory();
    now = directory.now.add(const Duration(minutes: 15));
    feed = _Feed();
    session = PlaybackSession(feed);
    controls = ChannelSwitching(session, directory, now: () => now);
  });
  tearDown(() {
    controls.dispose();
    session.dispose();
  });

  void picture() {
    feed.send(LiveEvent.playing);
    expect(session.confirmPicture(session.generation), isTrue);
  }

  void play(String id) {
    session.tune(LiveChannel(id));
    picture();
  }

  test('A, B, failed C returns to A then B and does not count failed or unrendered tunes', () {
    play('A');
    expect(controls.canReturn, isFalse);
    play('B');
    picture();
    session.tune(LiveChannel('C'));
    feed.send(LiveEvent.playing);
    final stale = session.generation;
    feed.send(LiveEvent.failed);
    expect(session.confirmPicture(stale), isFalse);
    expect(controls.canReturn, isTrue);
    controls.previous();
    picture();
    controls.previous();
    picture();
    expect(feed.channels, ['A', 'B', 'C', 'A', 'B']);
    directory.restricted.add('A');
    expect(controls.canReturn, isFalse);
    controls.previous();
    expect(feed.channels.last, 'B');
    session.stop();
    directory.restricted.clear();
    play('D');
    expect(controls.canReturn, isFalse);
  });

  test(
    'visible order skips restrictions, coalesces bursts and cancels a reversal',
    () {
      fakeAsync((time) {
        play('B');
        expect(controls.canStep(forward: false), isFalse);
        controls.step(forward: true);
        controls.step(forward: false);
        time.elapse(ChannelSwitching.settle);
        expect(feed.channels, ['B']);
        controls.step(forward: true);
        controls.step(forward: true);
        controls.step(forward: true);
        expect(controls.canStep(forward: true), isFalse);
        expect(feed.channels, ['B']);
        time.elapse(ChannelSwitching.settle);
        expect(feed.channels, ['B', 'C']);
        picture();
        controls.step(forward: false);
        time.elapse(ChannelSwitching.settle);
        expect(feed.channels.last, 'D');
        picture();
        controls.previous();
        expect(feed.channels.last, 'C');
      });
    },
  );

  test('failed Previous leaves the latest confirmed channel available', () {
    play('A');
    play('B');
    controls.previous();
    feed.send(LiveEvent.failed);
    expect(controls.canReturn, isTrue);
    controls.previous();
    picture();
    controls.previous();
    expect(feed.channels, ['A', 'B', 'A', 'B', 'A']);
  });

  test('out-of-order pictures, failures and reconnect timers cannot win a superseding selection', () {
    fakeAsync((time) {
      play('B');
      controls.step(forward: true);
      time.elapse(ChannelSwitching.settle);
      final stale = session.generation;
      final old = feed.streams.last;
      feed.send(LiveEvent.playing);
      controls.step(forward: true);
      time.elapse(ChannelSwitching.settle);
      picture();
      old
        ..add(LiveEvent.playing)
        ..add(LiveEvent.failed);
      expect(session.confirmPicture(stale), isFalse);
      expect(session.status, LiveStatus.playing);
      expect(session.channelId, 'D');
      feed.send(LiveEvent.interrupted);
      controls.previous();
      time.elapse(const Duration(minutes: 1));
      expect(feed.channels, ['B', 'A', 'D', 'B']);
      picture();
      controls.previous();
      expect(feed.channels.last, 'D');
    });
  });

  test('recheck the active group, access and ownership at dispatch, cancel on exit', () {
    fakeAsync((time) {
      play('B');
      controls.step(forward: true);
      directory.restricted.add('A');
      time.elapse(ChannelSwitching.settle);
      controls.step(forward: true);
      directory.order.remove('D');
      time.elapse(ChannelSwitching.settle);
      controls.step(forward: true);
      play('A');
      time.elapse(ChannelSwitching.settle);
      expect(feed.channels, ['B', 'A']);
      directory.restricted.remove('A');
      controls.step(forward: true);
      controls.dispose();
      time.elapse(ChannelSwitching.settle);
      expect(feed.channels, ['B', 'A']);
    });
  });

  for (final refusal in [
    LiveEvent.rejected,
    LiveEvent.blocked,
    LiveEvent.redirectBlocked,
    LiveEvent.providerLimit,
  ]) {
    test('no pending channel request survives $refusal', () {
      fakeAsync((time) {
        play('B');
        controls.step(forward: true);
        feed.send(refusal);
        time.elapse(ChannelSwitching.settle);
        expect(feed.channels, ['B']);
        expect(controls.banner, isNull);
      });
    });
  }

  test('banner observes the current visible tune and clock, never a protected programme', () {
    play('B');
    expect(controls.banner, (
      channel: 'Channel B',
      current: 'Now',
      next: 'Next',
      progress: 0.25,
    ));
    now = now.add(const Duration(minutes: 45));
    expect(controls.banner?.progress, isNull);
    expect(controls.banner?.current, isNull);
    directory.restricted.add('B');
    expect(controls.banner, isNull);
    expect(directory.queried, ['B', 'B', 'B']);
  });
}
