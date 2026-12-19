import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

class _Transport
    implements
        LiveTransport,
        VideoFailureSource,
        AudioFocusFailureSource,
        LiveRecoverySource,
        StreamFailureSource {
  @override
  StreamProblem? streamProblem;
  @override
  bool providerHostChanged = false;
  int edgeRequests = 0;
  @override
  Stream<LiveEvent> startAtLiveEdge(LiveChannel channel) {
    edgeRequests++;
    return start(channel, LiveFormat.hls);
  }

  void rotate() {
    providerHostChanged = true;
    attempts.last.add(LiveEvent.redirectBlocked);
  }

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
  void stop() {
    active = false;
    streamProblem = null;
    providerHostChanged = false;
  }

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
    LiveEvent.redirectBlocked,
    LiveEvent.incompatible,
  ]) {
    test('relock retires $event even after a later unlock', () {
      fakeAsync((time) {
        final source = _Restricted();
        final live = PlaybackSession(source);
        live.tune(LiveChannel('1', label: 'Private station'));
        source.providerHostChanged = event == LiveEvent.redirectBlocked;
        source.attempts.single
          ..add(LiveEvent.playing)
          ..add(event);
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

  test('focus loss during live recovery keeps the fresh window on retry', () {
    fakeAsync((time) {
      session.tune(channel);
      transport.attempts.single.add(LiveEvent.playing);
      transport.rotate();
      time.elapse(const Duration(seconds: 1));
      transport.audioFocusProblem = AudioFocusProblem.denied;
      transport.attempts.last.add(LiveEvent.failed);
      time.elapse(const Duration(minutes: 1));
      expect(session.status, LiveStatus.failed);
      expect(session.audioFocusProblem?.code, 'FOCUS-DENIED');
      expect(session.reconnectProblem, isNull);
      expect(transport.edgeRequests, 1);
      transport.audioFocusProblem = null;
      session.retry();
      expect(transport.edgeRequests, 2);
      transport.streamProblem = const StreamProblem(
        StreamOperation.open,
        StreamStage.headers,
        StreamCause.interrupted,
      );
      transport.attempts.last.add(LiveEvent.failed);
      time.flushMicrotasks();
      expect(session.audioFocusProblem, isNull);
      expect(session.streamProblem?.code, 'N1224');
    });
  });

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
  test('a fresh window ends on playback, fallback or a different channel', () {
    fakeAsync((time) {
      for (final event in [LiveEvent.playing, LiveEvent.incompatible, null]) {
        final source = _Transport();
        final live = PlaybackSession(source);
        live.tune(channel);
        source.attempts.single.add(LiveEvent.playing);
        time.flushMicrotasks();
        source.streamProblem = const StreamProblem(
          StreamOperation.refresh,
          StreamStage.response,
          StreamCause.emptyRedirect,
        );
        source.attempts.single.add(LiveEvent.redirectBlocked);
        time.flushMicrotasks();
        live.retry();
        expect(source.edgeRequests, 1);
        if (event == null) {
          live.tune(LiveChannel('2'));
        } else {
          source.attempts.last.add(event);
          if (event == LiveEvent.playing) {
            source.attempts.last.add(LiveEvent.interrupted);
          }
          time.elapse(const Duration(seconds: 1));
        }
        expect(source.calls, hasLength(3));
        expect(source.edgeRequests, 1);
        expect(
          source.calls.last,
          event == LiveEvent.incompatible
              ? LiveFormat.transportStream
              : LiveFormat.hls,
        );
        live.dispose();
      }
    });
  });
  for (final operation in [StreamOperation.open, StreamOperation.refresh]) {
    for (final cause in [
      StreamCause.missingRedirect,
      StreamCause.emptyRedirect,
    ]) {
      final refresh = operation == StreamOperation.refresh;
      PlaybackSession failLocation(FakeAsync time, _Restricted source) {
        final live = PlaybackSession(source);
        live.tune(channel);
        if (refresh) {
          source.attempts.single.add(LiveEvent.playing);
          time.flushMicrotasks();
        }
        source.streamProblem = StreamProblem(
          operation,
          StreamStage.response,
          cause,
        );
        source.attempts.single.add(LiveEvent.redirectBlocked);
        time.elapse(const Duration(minutes: 1));
        expect(live.status, LiveStatus.failed);
        expect(live.streamProblem?.cause, cause);
        expect(source.active, isFalse);
        expect(source.calls, [LiveFormat.hls]);
        return live;
      }

      test('focus denial preserves the retry window for $operation $cause', () {
        fakeAsync((time) {
          for (final relock in [false, true]) {
            final source = _Restricted();
            final live = failLocation(time, source);
            live.retry();
            expect(source.edgeRequests, refresh ? 1 : 0);
            source.audioFocusProblem = AudioFocusProblem.denied;
            source.attempts.last.add(LiveEvent.failed);
            time.elapse(const Duration(minutes: 1));
            expect(live.status, LiveStatus.failed);
            expect(live.audioFocusProblem?.code, 'FOCUS-DENIED');
            expect(live.streamProblem, isNull);
            expect(live.reconnectProblem, isNull);
            expect(source.calls, hasLength(2));
            expect(source.active, isFalse);
            source.audioFocusProblem = null;
            if (relock) source.failure = LiveAccessFailure.unavailable;
            live.retry();
            expect(source.calls, hasLength(relock ? 2 : 3));
            expect(source.edgeRequests, refresh ? (relock ? 1 : 2) : 0);
            expect(
              live.status,
              relock ? LiveStatus.blocked : LiveStatus.loading,
            );
            expect(live.audioFocusProblem, isNull);
            expect(live.streamProblem, isNull);
            expect(live.reconnectProblem, isNull);
            live.dispose();
          }
        });
      });
      test('only explicit retry rechecks access after $operation $cause', () {
        fakeAsync((time) {
          for (final relock in [false, true]) {
            final source = _Restricted();
            final live = failLocation(time, source);
            if (relock) source.failure = LiveAccessFailure.unavailable;
            live.retry();
            live.retry();
            expect(source.calls, [LiveFormat.hls, if (!relock) LiveFormat.hls]);
            expect(source.edgeRequests, refresh && !relock ? 1 : 0);
            expect(live.streamProblem, isNull);
            expect(
              live.status,
              relock ? LiveStatus.blocked : LiveStatus.loading,
            );
            live.dispose();
          }
        });
      });
    }
  }
  for (final issue in [
    const StreamProblem(
      StreamOperation.segment,
      StreamStage.response,
      StreamCause.missingRedirect,
    ),
    const StreamProblem(
      StreamOperation.refresh,
      StreamStage.response,
      StreamCause.emptyRedirect,
    ),
    const StreamProblem(
      StreamOperation.open,
      StreamStage.connection,
      StreamCause.emptyRedirect,
    ),
    for (final cause in [
      StreamCause.unsafe,
      StreamCause.address,
      StreamCause.tls,
      StreamCause.denied,
      StreamCause.backoff,
      StreamCause.rateLimit,
    ])
      StreamProblem(StreamOperation.open, StreamStage.response, cause),
  ]) {
    test('no redirect retry for unestablished ${issue.code}', () {
      fakeAsync((time) {
        session.tune(channel);
        transport.streamProblem = issue;
        transport.attempts.single.add(LiveEvent.redirectBlocked);
        time.elapse(const Duration(minutes: 1));
        expect(session.status, LiveStatus.redirectBlocked);
        session.retry();
        expect(transport.calls, hasLength(1));
      });
    });
  }

  test('rotations replace the stall timer and share the retry budget', () {
    fakeAsync((time) {
      session.tune(channel);
      final selection = session.selection;
      for (final delay in [1, 2, 0]) {
        final previous = transport.attempts.last;
        previous
          ..add(LiveEvent.playing)
          ..add(LiveEvent.buffering);
        time.elapse(const Duration(milliseconds: 4300));
        transport.streamProblem = const StreamProblem(
          StreamOperation.refresh,
          StreamStage.response,
          StreamCause.hostChange,
        );
        transport.rotate();
        previous
          ..add(LiveEvent.interrupted)
          ..add(LiveEvent.redirectBlocked);
        time.flushMicrotasks();
        expect(transport.active, isFalse);
        if (delay == 0) break;
        expect(session.status, LiveStatus.reconnecting);
        expect(session.reconnectProblem, isNull);
        time.elapse(Duration(milliseconds: delay * 1000 - 1));
        expect(transport.active, isFalse);
        time.elapse(const Duration(milliseconds: 1));
        expect(transport.active, isTrue);
        expect(session.selection, same(selection));
      }
      time.elapse(const Duration(minutes: 1));
      expect(transport.calls, List.filled(3, LiveFormat.hls));
      expect(session.status, LiveStatus.failed);
      expect(transport.edgeRequests, 2);
      expect(session.streamProblem, isNull);
      expect(session.reconnectProblem?.code, 'H226');
      expect(session.incompatibilities, isEmpty);
      session.retry();
      expect(transport.calls, List.filled(4, LiveFormat.hls));
      expect(transport.edgeRequests, 3);
      expect(session.reconnectProblem, isNull);
    });
  });

  for (final (event, status) in [
    (LiveEvent.providerLimit, LiveStatus.providerLimit),
    (LiveEvent.rejected, LiveStatus.rejected),
    (LiveEvent.blocked, LiveStatus.blocked),
    (LiveEvent.redirectBlocked, LiveStatus.failed),
  ]) {
    test('a fresh provider refusal stops recovery immediately: $event', () {
      fakeAsync((time) {
        session.tune(channel);
        transport.attempts.single.add(LiveEvent.playing);
        transport.rotate();
        time.elapse(const Duration(seconds: 1));
        transport.attempts.last.add(event);
        time.elapse(const Duration(minutes: 1));
        expect(session.status, status);
        final manual = event == LiveEvent.redirectBlocked;
        expect(session.reconnectProblem?.code, manual ? 'H127' : null);
        expect(transport.calls, hasLength(2));
        session.retry();
        expect(transport.calls, hasLength(manual ? 3 : 2));
      });
    });
  }

  test(
    'a fresh interruption retains the last stage after budget exhaustion',
    () {
      fakeAsync((time) {
        session.tune(channel);
        transport.attempts.single.add(LiveEvent.playing);
        transport.rotate();
        for (final delay in [1, 2]) {
          time.elapse(Duration(seconds: delay));
          transport.streamProblem = StreamProblem(
            StreamOperation.open,
            delay == 1 ? StreamStage.connection : StreamStage.headers,
            StreamCause.interrupted,
          );
          transport.attempts.last.add(LiveEvent.interrupted);
          time.flushMicrotasks();
        }
        expect(transport.calls, hasLength(3));
        expect(session.status, LiveStatus.failed);
        expect(session.streamProblem?.code, 'N1224');
        expect(session.reconnectProblem, isNull);
        session.retry();
        expect(session.streamProblem, isNull);
      });
    },
  );

  test('closing the account during host change cancels pending recovery', () {
    fakeAsync((time) {
      session.tune(channel);
      transport.attempts.single.add(LiveEvent.playing);
      transport.rotate();
      time.flushMicrotasks();
      session.dispose();
      time.elapse(const Duration(minutes: 1));
      expect(transport.calls, hasLength(1));
      expect(transport.active, isFalse);
      expect(session.channelId, isNull);
    });
  });

  test('switch and exit cancel rotation even with a delayed reply', () {
    fakeAsync((time) {
      session.tune(channel);
      final first = transport.attempts.single;
      first.add(LiveEvent.playing);
      transport.rotate();
      time.flushMicrotasks();
      session.tune(LiveChannel('2'));
      first.add(LiveEvent.redirectBlocked);
      transport.attempts.last.add(LiveEvent.playing);
      time.elapse(const Duration(minutes: 1));
      expect(session.channelId, '2');
      expect(session.status, LiveStatus.playing);
      transport.rotate();
      time.flushMicrotasks();
      session.stop();
      time.elapse(const Duration(minutes: 1));
      expect(session.status, LiveStatus.idle);
      expect(transport.calls, hasLength(2));
    });
  });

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
        transport.providerHostChanged = true;
        transport.attempts.single.add(failure);
        time.elapse(const Duration(minutes: 1));
        session.retry();
        expect(transport.calls, hasLength(1));
        expect(transport.active, isFalse);
      });
    });
  }
}
