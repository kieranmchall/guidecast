import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guide_presentation/guide_presentation.dart'
    show ScheduleBrowser;
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:guidecast/playback_activity.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_mpv/player_mpv.dart' show MpvDiagnostics;
import 'package:player_testing/player_testing.dart';
import 'package:protection_presentation/protection_presentation.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'visibility_macos.dart';
import 'visibility_trace.dart';

enum _Case {
  recorded,
  native,
  focus,
  covered,
  fullScreen,
  space,
  relock,
  hiddenRelock,
  expiry,
  suspendedExpiry,
  failedExpiry,
  publicPlayback,
  otherPlatform,
  paused,
  detached,
  stop,
  reset,
  shutdown,
}

// Use the platform channel so Flutter inserts the same intermediate states as
// it would for a native message. No pump here: rapid changes can share a frame.
Future<void> _send(WidgetTester tester, AppLifecycleState state) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/lifecycle',
      ByteData.sublistView(utf8.encode(state.toString())),
      null,
    );

void main() {
  testWidgets('trace caps event volume', (tester) async {
    await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Ready')));
    final player = ScriptedPlayer();
    addTearDown(player.dispose);
    final trace = VisibilityTrace(player);
    addTearDown(trace.close);
    for (var i = 0; i < 64; i++) {
      trace.didChangeAppLifecycleState(AppLifecycleState.inactive);
    }
    final snapshot = trace.records;
    expect(snapshot, hasLength(64));
    expect(trace.truncated, isFalse);
    trace.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(trace.records, snapshot);
    expect(trace.truncated, isTrue);
  });

  // Every platform covers the replay path with a controlled input. The Mac
  // job additionally supplies events from two independent AppKit processes.
  const samples = [
    '0 activate 0 0 1 1',
    '10 blur 1 0 1 1',
    '15 resign 1 0 1 1',
    '240 occlusion 0 0 0 0',
    '840 occlusion 0 0 1 1',
    '920 activate 0 0 1 1',
    '1150 entered 1 1 1 1',
    '1690 exited 1 1 1 1',
  ];
  test('key window changes alone do not generate lifecycle commands', () {
    expect(windowSteps(samples).map((s) => s.state), [
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    expect(() => windowSteps(samples.reversed.toList()), throwsStateError);
    expect(() => windowSteps(['invalid']), throwsStateError);
  });
  var captured = <WindowStep>[];
  if (captureWindows) {
    setUpAll(() async {
      captured = await captureWindowSteps();
    });
  }

  for (final kind in LibraryKind.values) {
    for (final scenario in _Case.values) {
      if (scenario == _Case.native && !captureWindows) continue;
      testWidgets(
        '${kind.name} lifecycle ${scenario.name}',
        (tester) async {
          const inactive = AppLifecycleState.inactive;
          const resumed = AppLifecycleState.resumed;
          const hidden = AppLifecycleState.hidden;
          await _send(tester, resumed);
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(1280, 720);
          addTearDown(tester.view.reset);
          var now = DateTime.utc(2026, 12, 17, 12);
          final db = MemoryDatabase();
          for (final section in LibraryKind.values) {
            db.beginSection(section)
              ..stage([
                GroupRow('g', 'Sample'),
                GroupRow('other', 'Other'),
                ListingRow(
                  '1',
                  'Fixture',
                  groups: ['g'],
                  guideId: 'a',
                  format: section == LibraryKind.movies ? 'mp4' : null,
                ),
                if (section == LibraryKind.live) ...[
                  ListingRow('3', 'Second channel', groups: ['g']),
                  ListingRow('4', 'Restricted channel', groups: ['other']),
                ],
              ])
              ..commit(success: now);
          }
          db.beginGuide(GuideSource.provider)
            ..stage([
              GuideStation('a'),
              GuideInterval(
                'a',
                now,
                now.add(const Duration(hours: 1)),
                'Bulletin',
              ),
            ])
            ..commit(now);
          db.cacheMovie('1', 'Fixture', TitleExtras(summary: 'Synthetic film'));
          db.cacheEpisodes('1', 'Fixture', [
            EpisodeRow('2', 'Pilot', season: 1, number: 1, format: 'mkv'),
          ]);
          final group = LibraryKey(kind, 'g');
          final other = LibraryKey(kind, 'other');
          final grant = scenario == _Case.publicPlayback ? other : group;
          if ({
            _Case.relock,
            _Case.hiddenRelock,
            _Case.expiry,
            _Case.suspendedExpiry,
            _Case.failedExpiry,
            _Case.publicPlayback,
            _Case.covered,
          }.contains(scenario)) {
            db.setProtected(grant, enabled: true);
            db.unlockGroup(grant);
          }
          final account = VaultAccount.generate();
          final vault = FakeVaultStore();
          final handle = vault.open(account);
          await handle.replace(
            ProviderCredentials(
              'https://provider.invalid',
              'synthetic',
              'fixture',
            ),
          );
          handle.close();
          late GuidecastSession session;
          var reset = false;
          final player = ScriptedPlayer();
          final frames = MpvDiagnostics();
          var awake = false;
          void Function() acquire() {
            expectSync(awake, isFalse);
            awake = true;
            return () {
              expectSync(awake, isTrue);
              awake = false;
            };
          }

          final trace = VisibilityTrace(player);
          addTearDown(trace.close);
          final network = FakeNetworkTransport(
            (_, _) => throw NetworkFailure.offline,
          );
          await tester.pumpWidget(
            GcApp(
              tv: false,
              home: SignedInLibrary(
                keepPlayingWhenHidden: scenario != _Case.otherPlatform,
                onReset: () => reset = true,
                video: (_) => const GcStatus(message: 'Synthetic picture'),
                now: () => now,
                openSession: () => session = GuidecastSession(
                  OriginPolicy(),
                  account: account,
                  databasePath: 'unused',
                  openDatabase: (_) => db,
                  openVault: vault.open,
                  createPlayer: (_) => player,
                  diagnostics: frames,
                  beginFocusedPlayback: (report) =>
                      beginFocusedPlayback(report, acquire: acquire),
                  connect: (policy) => ScopedNetworkClient(
                    network,
                    policy,
                    NetworkLimits(maxRetries: 0),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          Future<void> tap(String label) async {
            await tester.tap(find.text(label).first);
            await tester.pumpAndSettle();
          }

          switch (kind) {
            case LibraryKind.live:
              await tap('Live TV');
              await tap('Bulletin');
            case LibraryKind.movies:
              await tap('Movies');
              await tap('Fixture');
              await tap('Play');
            case LibraryKind.series:
              await tap('Series');
              await tap('Fixture');
              await tap('Season 1');
              await tap('Episode 1 · Pilot');
              await tap('Play episode');
          }
          Iterable<String> events() => trace.records.map((r) => r.event);
          expect(events(), ['player.opening', 'player.playing']);
          expect(trace.hasAudio, isTrue);
          expect(awake, isFalse);
          frames.onFirstFrame!(1);
          expect(awake, isTrue);
          Future<void> transition(AppLifecycleState state) async {
            await _send(tester, state);
            await tester.pump();
          }

          Future<void> controls() async {
            if (kind == LibraryKind.live) await tap('Bulletin');
            await tester.tap(find.byType(GcVideoSlot));
            await tester.pumpAndSettle();
            expect(find.text('Exit playback'), findsOneWidget);
          }

          void uninterrupted() {
            expect(player.commands, ['open']);
            expect(player.seeks, isEmpty);
            expect(trace.changedGeneration, isFalse);
            expect(trace.hasAudio, isTrue);
          }

          switch (scenario) {
            case _Case.focus:
            case _Case.covered:
            case _Case.fullScreen:
            case _Case.space:
              // Start with the live preview or a playing title, then reveal the
              // transport and pause on demand. Repeat without waiting for paint.
              await tester.pump(GcVideoSlot.inactivity);
              await tester.pumpAndSettle();
              var position = const Duration(seconds: 10);
              player.advance(position);
              await tester.pumpAndSettle();
              for (final visible in [false, true]) {
                final paused = visible && kind != LibraryKind.live;
                if (visible) await controls();
                if (paused) await tap('Pause');
                final anchor = FocusManager.instance.primaryFocus;
                expect(anchor, isNotNull);
                for (final rapid in [false, true]) {
                  final start = trace.records.length;
                  final before = events()
                      .where((e) => e.startsWith('player.'))
                      .toList();
                  Future<void> send(AppLifecycleState state) async {
                    await _send(tester, state);
                    expect(awake, !paused && state == resumed);
                    if (!rapid) await tester.pump();
                  }

                  Future<void> advance() async {
                    if (rapid) return;
                    uninterrupted();
                    if (!paused) {
                      position += const Duration(seconds: 1);
                      player.advance(position);
                    }
                    await tester.pump(const Duration(milliseconds: 100));
                    uninterrupted();
                    expect(trace.position, position);
                  }

                  switch (scenario) {
                    case _Case.focus:
                      // Another app becomes active while part of the view stays visible.
                      await send(inactive);
                      if (!rapid) {
                        expect(
                          FocusManager.instance.rootScope.hasPrimaryFocus,
                          isTrue,
                        );
                        expect(find.text('Synthetic picture'), findsOneWidget);
                      }
                      await advance();
                      await send(resumed);
                    case _Case.covered:
                      // Visibility returns before the app becomes active.
                      await send(inactive);
                      await send(hidden);
                      if (!rapid) {
                        db.setProtected(other, enabled: true);
                        await tester.pump();
                        uninterrupted();
                      }
                      await advance();
                      await send(inactive);
                      if (!rapid) {
                        await tester.pumpAndSettle();
                        expect(find.text('Synthetic picture'), findsOneWidget);
                        if (!visible && kind == LibraryKind.live) {
                          expect(find.text('Second channel'), findsOneWidget);
                          expect(find.text('Restricted channel'), findsNothing);
                          expect(
                            find.text('Updating visible channels…'),
                            findsNothing,
                          );
                          // A stale activation cannot tune the visible second
                          // channel until the window becomes active.
                          final browser = tester.widget<ScheduleBrowser>(
                            find.byType(ScheduleBrowser),
                          );
                          browser.onTune('3', 'Second channel');
                          await tester.pump();
                          uninterrupted();
                        }
                      }
                      await send(resumed);
                      expect(db.groupAccess(group), GroupAccess.unlocked);
                    case _Case.fullScreen:
                      // Only the native window bounds change. The first cycle
                      // stays in the live guide, independent of in-app expansion.
                      tester.view.physicalSize = const Size(1440, 900);
                      await advance();
                      if (!rapid && kind != LibraryKind.live) {
                        expect(
                          tester.getSize(find.byType(GcVideoSlot)),
                          const Size(1440, 900),
                        );
                      }
                      tester.view.physicalSize = const Size(1280, 720);
                    case _Case.space:
                      // A direct occlusion event, then activation before a
                      // visible notification. Flutter inserts inactive both ways.
                      await send(hidden);
                      await advance();
                      await send(resumed);
                    default:
                      fail('Unexpected model');
                  }
                  await tester.pumpAndSettle();
                  final expected = switch (scenario) {
                    _Case.focus => ['app.inactive', 'app.resumed'],
                    _Case.fullScreen => ['window.metrics', 'window.metrics'],
                    _ => [
                      'app.inactive',
                      'app.hidden',
                      'app.inactive',
                      'app.resumed',
                    ],
                  };
                  expect(awake, !paused);
                  expect(events().skip(start), expected);
                  expect(
                    events().where((e) => e.startsWith('player.')),
                    before,
                  );
                  expect(
                    before.last,
                    paused ? 'player.paused' : 'player.playing',
                  );
                  uninterrupted();
                  expect(FocusManager.instance.primaryFocus, same(anchor));
                  expect(
                    find.text('Exit playback'),
                    visible ? findsOneWidget : findsNothing,
                  );
                }
              }
              if (scenario == _Case.focus) {
                void deactivate() =>
                    tester.binding.handleAppLifecycleStateChanged(inactive);
                Future<void> checkReturn({bool exit = false}) async {
                  await tester.pumpAndSettle();
                  expect(find.text('Exit playback'), findsNothing);
                  expect(
                    FocusManager.instance.rootScope.hasPrimaryFocus,
                    isTrue,
                  );
                  await transition(resumed);
                  await tester.pumpAndSettle();
                  expect(find.text('Exit playback'), findsNothing);
                  final slot = tester.widget<GcVideoSlot>(
                    find.byType(GcVideoSlot),
                  );
                  expect(slot.focusNode?.hasPrimaryFocus, isTrue);
                  expect(
                    events().where((e) => e.startsWith('player.')).last,
                    kind == LibraryKind.live
                        ? 'player.playing'
                        : 'player.paused',
                  );
                  uninterrupted();
                  if (!exit) {
                    await tester.tap(find.byType(GcVideoSlot));
                    await tester.pumpAndSettle();
                    expect(find.text('Exit playback'), findsOneWidget);
                    return;
                  }
                  // Back from the focused picture exits the theatre without
                  // relying on how different media handle their activation key.
                  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
                  await tester.pumpAndSettle();
                  expect(find.byWidget(slot), findsNothing);
                  if (kind == LibraryKind.live) {
                    expect(find.text('Synthetic picture'), findsOneWidget);
                    uninterrupted();
                  } else {
                    expect(player.commands, ['open', 'stop']);
                  }
                }

                // The idle timer posts a request while active. A switch wins
                // before the layout that would give the picture focus.
                Timer(GcVideoSlot.inactivity, deactivate);
                await tester.pump(GcVideoSlot.inactivity);
                await checkReturn();

                // The controls disappear while hidden. On the first resume
                // the picture still needs layout, then we switch away again.
                await transition(hidden);
                await tester.pump(GcVideoSlot.inactivity);
                await _send(tester, resumed);
                Timer.run(deactivate);
                await tester.pump(Duration.zero);
                await checkReturn();

                await transition(inactive);
                await tester.pump(GcVideoSlot.inactivity);
                await tester.pumpAndSettle();
                expect(FocusManager.instance.rootScope.hasPrimaryFocus, isTrue);
                await _send(tester, resumed);
                await transition(inactive);
                await checkReturn(exit: true);
              }
            case _Case.recorded:
            case _Case.native:
              final steps = scenario == _Case.native
                  ? captured
                  : windowSteps(samples);
              if (steps.isEmpty) {
                markTestSkipped(
                  'No usable AppKit events. Native replay unverified.',
                );
              } else {
                var elapsed = Duration.zero;
                for (final step in steps) {
                  await tester.pump(step.elapsed - elapsed);
                  await transition(step.state);
                  expect(awake, step.state == resumed);
                  elapsed = step.elapsed;
                  uninterrupted();
                }
                await transition(resumed);
                uninterrupted();
              }
            case _Case.stop:
              if (kind != LibraryKind.live) await controls();
              await transition(inactive);
              if (kind == LibraryKind.live) {
                session.playback.stop();
              } else {
                await tap('Exit playback');
              }
              await transition(resumed);
              await tester.pump(const Duration(seconds: 10));
              expect(player.commands, ['open', 'stop']);
            case _Case.relock:
            case _Case.hiddenRelock:
              await transition(scenario == _Case.relock ? inactive : hidden);
              uninterrupted();
              db.relockGroups();
              await tester.pump();
              expect(player.commands, ['open', 'stop']);
              await transition(resumed);
              expect(db.groupAccess(group), GroupAccess.locked);
            case _Case.expiry:
            case _Case.suspendedExpiry:
            case _Case.failedExpiry:
            case _Case.publicPlayback:
              const sample = Duration(seconds: 12);
              player.advance(sample);
              await tester.pump();
              await transition(hidden);
              uninterrupted();
              if (kind != LibraryKind.live) {
                final key = kind == LibraryKind.movies
                    ? ProgressKey.movie('1')
                    : ProgressKey.episode('1', '2');
                expect(db.progress.read(key)?.position, sample);
              }
              db.failRelock = scenario == _Case.failedExpiry;
              now = now.add(const Duration(minutes: 5));
              if (scenario == _Case.suspendedExpiry) {
                // No timer delivery. Uncover while another app is still active.
                await transition(inactive);
              } else {
                await tester.pump(const Duration(minutes: 5));
              }
              if (scenario == _Case.publicPlayback) {
                uninterrupted();
              } else {
                expect(player.commands, ['open', 'stop']);
              }
              if (!db.failRelock)
                expect(db.groupAccess(grant), GroupAccess.locked);
              await transition(resumed);
              await tester.pumpAndSettle();
              if (db.failRelock) {
                expect(find.text('Library locked'), findsOneWidget);
                expect(find.textContaining('AC2615'), findsOneWidget);
                expect(find.text('Synthetic picture'), findsNothing);
              }
              db.failRelock = false;
              if (scenario == _Case.publicPlayback) uninterrupted();
            case _Case.otherPlatform:
            case _Case.paused:
            case _Case.detached:
              final state = switch (scenario) {
                _Case.paused => AppLifecycleState.paused,
                _Case.detached => AppLifecycleState.detached,
                _ => hidden,
              };
              // Independent negative control: detached must stop even if the
              // platform skipped paused while hidden.
              if (state == AppLifecycleState.detached) {
                await transition(hidden);
                uninterrupted();
                tester.binding.handleAppLifecycleStateChanged(state);
                await tester.pump();
              } else {
                await transition(state);
              }
              expect(
                events(),
                containsAllInOrder(['app.${state.name}', 'player.stopped']),
              );
              await transition(resumed);
              await tester.pumpAndSettle();
              expect(player.commands, ['open', 'stop']);
            case _Case.reset:
              final gate = tester.widget<ProtectionGate>(
                find.byType(ProtectionGate, skipOffstage: false),
              );
              await transition(hidden);
              uninterrupted();
              gate.reset();
              await tester.pump();
              expect(player.commands, ['open', 'stop']);
              await transition(resumed);
              await tester.pumpAndSettle();
              expect(reset, isTrue);
            case _Case.shutdown:
              // An ordinary root unmount is independent of lifecycle delivery.
              uninterrupted();
          }
          await tester.pumpWidget(
            const GcApp(home: GcStatus(message: 'Closed')),
          );
          await tester.pumpAndSettle();
          expect(player.commands, ['open', 'stop']);
          expect(
            events()
                .where((e) => e.startsWith('player.'))
                .toList()
                .reversed
                .take(2),
            ['player.closed', 'player.stopped'],
          );
          expect(awake, isFalse);
          expect(session.activityFailure, isNull);
          expect(trace.truncated, isFalse);
        },
        variant: scenario == _Case.focus
            ? TargetPlatformVariant.desktop()
            : const DefaultTestVariant(),
      );
    }
  }
}
