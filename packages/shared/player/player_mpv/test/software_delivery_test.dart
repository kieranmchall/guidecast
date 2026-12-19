import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/src/engine.dart'
    show SoftwareDelivery, framesFor, completeFor, validFor;

import 'fixtures.dart';

void main() {
  final nativeOutput = Platform.isMacOS
      ? VideoOutput.noRegistry
      : VideoOutput.software;
  test(
    'only the current conversion can fail the display and never reopens media',
    () async {
      final fixtures = Fixtures();
      await fixtures.start();
      addTearDown(fixtures.close);
      final diagnostics = MpvDiagnostics();
      final player = createMpvPlayer(
        fixtures.policy,
        silent: true,
        diagnostics: diagnostics,
      );
      addTearDown(player.dispose);
      final failures = <PlaybackFailed>[];
      final events = player.events
          .where((event) => event is PlaybackFailed)
          .cast<PlaybackFailed>()
          .listen(failures.add);
      addTearDown(events.cancel);
      final source = fixtures.source('/movie.mp4', StreamFormat.mp4);
      var opens = 0;
      final pixels = <Uint8List>[];
      final display = framesFor(player, display: true).listen((frame) {
        final rgba = frame?.rgba;
        if (rgba == null) return;
        pixels.add(rgba);
        if (pixels.length == 1) {
          completeFor(player, rgba, failed: false);
        } else if (pixels.length == 2) {
          // A second observer of the first buffer finishes late. The
          // player must keep delivering until a current conversion fails.
          completeFor(player, pixels.first, failed: true);
          completeFor(player, rgba, failed: false);
        } else {
          completeFor(player, rgba, failed: true);
        }
      });
      addTearDown(display.cancel);
      final generation = await player.open(MediaKind.onDemand, (tune) {
        opens++;
        return source(tune);
      });
      for (var n = 0; n < 100 && failures.isEmpty; n++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(pixels, hasLength(3));
      expect(failures.single.generation, generation);
      expect(failures.single.failure, PlayerFailure.videoConversion);
      expect(failures.single.unsupported, isNull);
      expect(failures.single.seekFailure, isNull);
      expect(diagnostics.output, nativeOutput);
      expect(opens, 1);
    },
  );

  test('seek invalidates cached pixels and a paused replay failure survives another display leaving', () async {
    final fixtures = Fixtures();
    await fixtures.start();
    addTearDown(fixtures.close);
    final diagnostics = MpvDiagnostics();
    final player = createMpvPlayer(
      fixtures.policy,
      silent: true,
      diagnostics: diagnostics,
    );
    addTearDown(player.dispose);
    const limit = Duration(seconds: 5);
    final source = fixtures.source('/movie.mp4', StreamFormat.mp4);
    final failures = <PlaybackFailed>[];
    final events = player.events.listen((event) {
      if (event is PlaybackFailed) failures.add(event);
    });
    addTearDown(events.cancel);
    await player.open(MediaKind.onDemand, source);
    final old = (await framesFor(
      player,
    ).firstWhere((f) => f?.rgba != null).timeout(limit))!.rgba!;
    expect(validFor(player, old), isTrue);
    player.seek(const Duration(seconds: 2));
    expect(validFor(player, old), isFalse);
    final replay = await framesFor(player, display: true).first.timeout(limit);
    expect(replay?.rgba, isNot(same(old)));
    completeFor(player, old, failed: true);
    await framesFor(player).firstWhere((f) => f?.rgba != null).timeout(limit);
    final paused = player.events.firstWhere(
      (e) => e is PhaseChanged && e.phase == PlaybackPhase.paused,
    );
    player.pause(true);
    await paused.timeout(limit);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(failures, isEmpty);
    final a = StreamIterator(framesFor(player, display: true));
    final b = StreamIterator(framesFor(player, display: true));
    addTearDown(a.cancel);
    addTearDown(b.cancel);
    expect(await a.moveNext().timeout(limit), isTrue);
    expect(await b.moveNext().timeout(limit), isTrue);
    final current = a.current!.rgba!;
    expect(b.current?.rgba, same(current));
    expect(validFor(player, current), isTrue);
    await a.cancel();
    completeFor(player, current, failed: true);
    await Future<void>.delayed(Duration.zero);
    expect(failures.single.failure, PlayerFailure.videoConversion);
    expect(validFor(player, current), isFalse);
    expect(diagnostics.output, nativeOutput);
  });

  final first = Uint8List(4);
  final next = Uint8List(4);
  late Duration now;
  late SoftwareDelivery delivery;

  setUp(() {
    now = Duration.zero;
    delivery = SoftwareDelivery(now: () => now);
  });

  bool deferred() => delivery.defer(playing: true, redraw: false);

  test(
    'passive observers owe no reply and the final detach clears the wait',
    () {
      delivery.sent(first);
      expect(deferred(), isFalse);
      delivery.attach();
      delivery.attach();
      expect(deferred(), isFalse);
      delivery.sent(next);
      expect(deferred(), isTrue);
      delivery.detach();
      expect(deferred(), isTrue);
      delivery.detach();
      expect(deferred(), isFalse);
      expect(delivery.complete(next), isFalse);
      delivery.sent(first);
      expect(deferred(), isFalse);
    },
  );

  test('reserve before delivery, bypass pause and forced redraw, expire a lost reply', () {
    delivery.attach();
    delivery.sent(first);
    expect(delivery.defer(playing: false, redraw: false), isFalse);
    expect(delivery.defer(playing: true, redraw: true), isFalse);
    now = const Duration(milliseconds: 124);
    expect(deferred(), isTrue);
    now = const Duration(milliseconds: 125);
    expect(deferred(), isFalse);
    delivery.sent(next);
    expect(deferred(), isTrue);
    expect(delivery.complete(first), isFalse);
    expect(deferred(), isTrue);
    expect(delivery.complete(next), isTrue);
    expect(deferred(), isFalse);
  });

  test(
    'late completions from another observer or a previous tune are ignored',
    () {
      delivery.attach();
      delivery.attach();
      delivery.sent(first);
      expect(delivery.complete(first), isTrue);
      delivery.sent(next);
      expect(delivery.complete(first), isFalse);
      expect(deferred(), isTrue);
      delivery.reset();
      expect(deferred(), isFalse);
      delivery.sent(Uint8List(4));
      expect(delivery.complete(next), isFalse);
      expect(deferred(), isTrue);
      final independent = SoftwareDelivery()..attach();
      expect(independent.defer(playing: true, redraw: false), isFalse);
    },
  );
}
