import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

class _Transport
    implements LiveTransport, VideoFailureSource, AudioFocusFailureSource {
  @override
  AudioFocusProblem? audioFocusProblem;
  @override
  VideoProblem? videoProblem;
  @override
  TrackResult selectTrack(PlaybackTrack choice) =>
      fail('unexpected track selection');
  @override
  PlaybackInformation? get information => null;
  @override
  LiveIncompatibility? incompatibility;
  final calls = <LiveFormat>[];
  final attempts = <StreamController<LiveEvent>>[];
  bool active = false;
  @override
  void stop() => active = false;

  @override
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format) {
    expect(active, isFalse);
    active = true;
    calls.add(format);
    attempts.add(StreamController<LiveEvent>());
    return attempts.last.stream;
  }
}

final class _Restricted extends _Transport implements LiveAccess {
  final changes = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get accessChanges => changes.stream;
  LiveAccessFailure? failure;
  @override
  LiveAccessFailure? get accessFailure => null;
  @override
  LiveAccessFailure? restriction(LiveChannel channel) => failure;
}

void main() {
  late _Transport transport;
  late PlaybackSession session;
  final channel = LiveChannel('1');
  setUp(() {
    transport = _Transport();
    session = PlaybackSession(transport);
    addTearDown(session.dispose);
  });
  for (final event in [
    LiveEvent.failed,
    LiveEvent.interrupted,
    LiveEvent.incompatible,
  ]) {
    test('relock retires $event even after a later unlock', () {
      fakeAsync((time) {
        final source = _Restricted();
        final live = PlaybackSession(source);
        live.tune(LiveChannel('1', label: 'Private station'));
        source.attempts.single.add(event);
        time.flushMicrotasks();
        source.failure = LiveAccessFailure.unavailable;
        source.changes.add(null);
        expect(live.status, LiveStatus.blocked);
        expect(live.restriction?.code, 'L101');
        expect(live.channelLabel, isNull);
        expect(live.channelId, isNull);
        expect(source.changes.hasListener, isFalse);
        source.failure = null;
        live.retry();
        time.elapse(const Duration(minutes: 1));
        expect(source.calls, [LiveFormat.hls]);
        live.dispose();
      });
    });
  }

  test('an unreadable retry before notification cannot open the transport', () {
    fakeAsync((time) {
      final source = _Restricted();
      final live = PlaybackSession(source);
      live.tune(channel);
      source.attempts.single.add(LiveEvent.failed);
      time.flushMicrotasks();
      source.failure = LiveAccessFailure.unknown;
      live.retry();
      expect(live.restriction?.code, 'L100');
      expect(live.status, LiveStatus.blocked);
      expect(source.calls, [LiveFormat.hls]);
      live.dispose();
    });
  });

  test('only the current, allowed preview can expand', () {
    fakeAsync((time) {
      var allowed = true;
      final action = SelectProgramme(session, (id) => allowed && id == '1');
      final opened = <String>[];
      void select(String id, String label) => opened.add('$id $label');
      action.activate('2', 'Locked', select);
      expect(opened, isEmpty);
      expect(SelectProgramme.expands(session, '1'), isFalse);
      session.tune(LiveChannel('1', label: 'First'));
      expect(SelectProgramme.expands(session, '1'), isTrue);
      expect(SelectProgramme.expands(session, '2'), isFalse);
      expect(action.preview(select), isNull);
      transport.attempts.single.add(LiveEvent.playing);
      time.flushMicrotasks();
      final first = action.preview(select)!;
      expect(action.preview(select)!.generation, same(first.generation));
      first.open();
      expect(opened, ['1 First']);
      allowed = false;
      first.open();
      allowed = true;
      session.stop();
      first.open();
      // A replacement can even reuse the same channel identity.
      session.tune(channel);
      transport.attempts.last.add(LiveEvent.playing);
      time.flushMicrotasks();
      expect(action.preview(select)!.generation, isNot(same(first.generation)));
      first.open();
      expect(opened, ['1 First']);
      expect(transport.calls, hasLength(2));
    });
  });

  test(
    'a stall can recover without a second stream or exhaust two retries',
    () {
      fakeAsync((time) {
        session.tune(channel);
        expect(session.status, LiveStatus.loading);
        transport.attempts.single
          ..add(LiveEvent.playing)
          ..add(LiveEvent.buffering);
        time.elapse(const Duration(seconds: 3));
        expect(session.status, LiveStatus.reconnecting);
        transport.attempts.single.add(LiveEvent.playing);
        time.elapse(const Duration(seconds: 8));
        expect(session.status, LiveStatus.playing);
        expect(transport.calls, hasLength(1));
        transport.attempts.single.add(LiveEvent.buffering);
        time.elapse(const Duration(seconds: 6));
        expect(transport.calls, hasLength(2));
        transport.attempts.last.add(LiveEvent.interrupted);
        time.elapse(const Duration(seconds: 2));
        transport.attempts.last.add(LiveEvent.interrupted);
        time.elapse(const Duration(minutes: 1));
        expect(transport.calls, hasLength(3));
        expect(session.status, LiveStatus.failed);
        expect(transport.active, isFalse);
        session.retry();
        expect(transport.calls, hasLength(4));
        session.stop();
        expect(transport.active, isFalse);
      });
    },
  );

  test('focus failure waits for manual retry and keeps the current format', () {
    fakeAsync((time) {
      session.tune(channel);
      transport.attempts.single.add(LiveEvent.incompatible);
      time.elapse(const Duration(seconds: 1));
      transport.audioFocusProblem = AudioFocusProblem.timeout;
      transport.attempts.last.add(LiveEvent.failed);
      time.elapse(const Duration(minutes: 1));
      expect(session.status, LiveStatus.failed);
      expect(session.audioFocusProblem?.code, 'FOCUS-TIMEOUT');
      expect(transport.active, isFalse);
      expect(transport.calls, [LiveFormat.hls, LiveFormat.transportStream]);
      session.retry();
      expect(transport.calls, [
        LiveFormat.hls,
        LiveFormat.transportStream,
        LiveFormat.transportStream,
      ]);
      expect(session.audioFocusProblem, isNull);
    });
  });

  test(
    'lost output stops retries and manual recovery keeps the current format',
    () {
      fakeAsync((time) {
        session.tune(channel);
        transport.attempts.single.add(LiveEvent.incompatible);
        time.elapse(const Duration(seconds: 1));
        transport.videoProblem = VideoProblem.videoContext;
        transport.attempts.last
          ..add(LiveEvent.playing)
          ..add(LiveEvent.buffering)
          ..add(LiveEvent.failed);
        time.elapse(const Duration(minutes: 1));
        expect(session.status, LiveStatus.failed);
        expect(session.videoProblem?.code, 'VIDEO-CONTEXT');
        expect(transport.active, isFalse);
        expect(transport.calls, [LiveFormat.hls, LiveFormat.transportStream]);
        session.retry();
        expect(transport.calls, [
          LiveFormat.hls,
          LiveFormat.transportStream,
          LiveFormat.transportStream,
        ]);
        expect(session.videoProblem, isNull);
      });
    },
  );

  test('one compatible fallback, then an explicit retry is needed', () {
    fakeAsync((time) {
      session.tune(channel);
      transport.attempts.last.add(LiveEvent.incompatible);
      time.elapse(const Duration(seconds: 1));
      transport.attempts.last.add(LiveEvent.incompatible);
      time.elapse(const Duration(minutes: 1));
      expect(transport.calls, [LiveFormat.hls, LiveFormat.transportStream]);
      expect(session.status, LiveStatus.failed);
    });
  });
  test('terminal attempts preserve both causes and retry clears them', () {
    fakeAsync((time) {
      session.tune(channel);
      transport.incompatibility = const LiveIncompatibility(
        LiveFormat.hls,
        LiveOperation.refresh,
        LiveCause.missing,
      );
      transport.attempts.last.add(LiveEvent.incompatible);
      time.elapse(const Duration(seconds: 1));
      expect(session.incompatibilities, isEmpty);
      transport.incompatibility = const LiveIncompatibility(
        LiveFormat.transportStream,
        LiveOperation.player,
        LiveCause.frameLimit,
      );
      transport.attempts.last.add(LiveEvent.incompatible);
      time.flushMicrotasks();
      expect(session.status, LiveStatus.failed);
      expect(session.incompatibilities.map((issue) => issue.code), [
        'H201',
        'T321',
      ]);
      session.retry();
      expect(session.incompatibilities, isEmpty);
      session.stop();
      expect(session.incompatibilities, isEmpty);
    });
  });
  for (final event in [
    LiveEvent.playing,
    LiveEvent.rejected,
    LiveEvent.failed,
    LiveEvent.blocked,
    LiveEvent.providerLimit,
  ]) {
    test('fallback $event clears the first incompatibility', () {
      fakeAsync((time) {
        session.tune(channel);
        transport.attempts.single.add(LiveEvent.incompatible);
        time.elapse(const Duration(seconds: 1));
        transport.attempts.last.add(event);
        time.flushMicrotasks();
        expect(session.incompatibilities, isEmpty);
        if (event == LiveEvent.playing) {
          transport.attempts.last.add(LiveEvent.incompatible);
          time.flushMicrotasks();
          expect(
            session.incompatibilities.single.format,
            LiveFormat.transportStream,
          );
        }
      });
    });
  }
  test('switch and Back invalidate late failures and scheduled retries', () {
    fakeAsync((time) {
      session.tune(channel);
      transport.attempts.first.add(LiveEvent.interrupted);
      time.flushMicrotasks();
      session.tune(LiveChannel('2'));
      transport.attempts.first.add(LiveEvent.rejected);
      transport.attempts.last.add(LiveEvent.playing);
      time.elapse(const Duration(minutes: 1));
      expect(session.status, LiveStatus.playing);
      transport.attempts.last.add(LiveEvent.buffering);
      time.flushMicrotasks();
      session.stop();
      time.elapse(const Duration(minutes: 1));
      expect(session.status, LiveStatus.idle);
      expect(transport.calls, hasLength(2));
    });
  });
  for (final failure in [
    LiveEvent.rejected,
    LiveEvent.blocked,
    LiveEvent.redirectBlocked,
    LiveEvent.providerLimit,
  ]) {
    test('never retries $failure', () {
      fakeAsync((time) {
        session.tune(channel);
        transport.attempts.single.add(failure);
        time.elapse(const Duration(minutes: 1));
        session.retry();
        expect(transport.calls, hasLength(1));
        expect(transport.active, isFalse);
      });
    });
  }
}
