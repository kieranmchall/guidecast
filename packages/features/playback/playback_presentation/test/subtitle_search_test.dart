import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:playback_presentation/playback_presentation.dart';

final class _Playback implements OnDemandSession, PlaybackAccess {
  final access = StreamController<void>.broadcast();
  @override
  Stream<void> get accessChanges => access.stream;
  final events = StreamController<OnDemandProgress>();
  late OnDemandTarget target;
  var starts = 0;
  var submissions = 0;
  SubtitleSearchProblem? savedProblem;
  TrackRestoreFailures? restoreFailures;
  TrackResult? trackProblem, pauseProblem, submission;
  @override
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed) {
    target = item;
    starts++;
    tick(1);
    return events.stream;
  }

  void tick(int second) => events.add((
    phase: pauseProblem == TrackResult.resumeRejected
        ? OnDemandPhase.paused
        : OnDemandPhase.playing,
    information: PlaybackInformation(
      7,
      target.identity,
      fps: 24,
      savedSubtitleProblem: savedProblem,
      restoreFailures: restoreFailures,
      trackProblem: trackProblem,
      pauseProblem: pauseProblem,
      tracks: trackProblem != null || submission != null || pauseProblem != null
          ? [
              const PlaybackTrack('Audio 1', subtitle: false, selected: true),
              const PlaybackTrack(
                'Subtitles off',
                subtitle: true,
                selected: true,
              ),
              const PlaybackTrack(
                'Subtitle 1',
                subtitle: true,
                selected: false,
              ),
            ]
          : savedProblem != null
          ? const [
              PlaybackTrack('Audio 1', subtitle: false, selected: true),
              PlaybackTrack('Subtitles off', subtitle: true, selected: true),
            ]
          : target.episode == null
          ? null
          : const [],
    ),
    position: Duration(seconds: second),
    duration: null,
    seek: false,
    resumeFailure: null,
  ));
  @override
  void pause(bool paused) => fail('Unexpected pause');
  @override
  void seek(Duration position) => fail('Unexpected seek');
  @override
  TrackResult selectTrack(PlaybackTrack choice) {
    if (submission != null && choice.label == 'Subtitle 1') {
      submissions++;
      return submission!;
    }
    return fail('Unexpected selection');
  }

  @override
  void stop() {}
}

final class _Directory implements SubtitleDirectory {
  final queries = <SubtitleMetadata>[];
  final replies = <Completer<List<SubtitleFile>>>[];
  int cancelled = 0;
  @override
  Future<List<SubtitleFile>> search(
    SubtitleMetadata query, {
    required Future<void> cancelled,
  }) {
    queries.add(query);
    cancelled.then((_) => this.cancelled++);
    final reply = Completer<List<SubtitleFile>>();
    replies.add(reply);
    return reply.future;
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Future<ByteData> font(String name) async {
      final file = File(
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
      );
      return ByteData.sublistView(await file.readAsBytes());
    }

    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    final mode = tv ? 'tv' : 'desktop';
    for (final scenario in [
      'choose',
      'language',
      'download',
      'download-back',
      'download-relock',
      'unavailable',
      'relock',
      'retry',
      'empty-file',
      'saved-file',
      'saved-private',
      'embedded-switch',
      'submission',
    ]) {
      testWidgets('$mode subtitle search without embedded tracks · $scenario', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final session = _Playback();
        final restoring = scenario == 'saved-file';
        final privateFile = scenario == 'saved-private';
        if (privateFile)
          session.savedProblem = SubtitleSearchProblem.restorePrivate;
        if (scenario == 'submission')
          session.submission = TrackResult.subtitleSubmission;
        if (scenario == 'embedded-switch')
          session.trackProblem = TrackResult.subtitleRejected;
        if (restoring) session.savedProblem = SubtitleSearchProblem.fileChanged;
        addTearDown(session.events.close);
        addTearDown(session.access.close);
        final directory = _Directory();
        final chosen = <SubtitleFile>[];
        final downloads = <SubtitleFile>[];
        late Completer<void Function()> download;
        var cancellations = 0;
        final downloading = scenario.startsWith('download');
        var empty = scenario == 'empty-file';
        var allowed = true;
        final media = tv ? SubtitleMedia.episode : SubtitleMedia.movie;
        final item = OnDemandTarget(
          '91',
          '[Studio] Luma 7Q [HD]',
          format: 'mp4',
          episode: tv ? (id: '5', title: 'Arc A7', season: 0, number: 2) : null,
        );
        var deviceLanguage = 'de';
        final local = scenario == 'language' || scenario == 'unavailable';
        final watch = WatchOnDemand(
          session,
          subtitles: scenario == 'unavailable' ? null : directory,
          preferredLanguage: local ? null : 'fr',
          deviceLanguage: () => deviceLanguage,
          subtitleMetadata: (_) => SubtitleMetadata(
            media,
            'Luma 7Q',
            feedLabel: 'Studio',
            language: 'fr',
            year: tv ? null : 2024,
          ),
          downloadSubtitle: !downloading
              ? null
              : (
                  file, {
                  required selection,
                  required generation,
                  required current,
                  required cancelled,
                }) {
                  downloads.add(file);
                  cancelled.then((_) => cancellations++);
                  download = Completer();
                  return download.future;
                },
          receiveSubtitle:
              (
                file, {
                required selection,
                required generation,
                required current,
              }) {
                expect(selection, same(item.selectionToken));
                expect(generation, 7);
                expect(current(), isTrue);
                if (empty) throw SubtitleSearchProblem.fileEmpty;
                chosen.add(file);
              },
        );
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: const GcPage(
              title: 'Library',
              body: GcStatus(message: 'Ready'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final closed = showOnDemand(
          tester.element(find.text('Ready')),
          watch,
          item,
          (_) => const GcStatus(message: 'Picture'),
          () => allowed,
        );
        await tester.pumpAndSettle();
        final picture = tester.element(find.text('Picture'));
        final activate = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          if (tv) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pumpAndSettle();
        }

        Future<void> capture([String suffix = '']) async {
          final root = Platform.environment['GUIDECAST_EVIDENCE'];
          if (root == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$root/$mode-$scenario$suffix.rgba')
                .writeAsBytes(bytes!.buffer.asUint8List());
          });
        }

        if (privateFile) {
          expect(find.textContaining('(OS834)').hitTestable(), findsOneWidget);
        }
        if (restoring) {
          expect(
            find
                .textContaining(
                  'Saved subtitles changed. Search again. (OS822)',
                )
                .hitTestable(),
            findsOneWidget,
          );
          await capture('-notice');
          session.savedProblem = SubtitleSearchProblem.restorePrivate;
          session.tick(1);
          await tester.pumpAndSettle();
          expect(
            find
                .textContaining(
                  'Saved subtitles contained private data. Search again. (OS834)',
                )
                .hitTestable(),
            findsOneWidget,
          );
          await capture('-private');
          session.savedProblem = SubtitleSearchProblem.fileMissing;
          session.tick(2);
          await tester.pumpAndSettle();
        }
        await press(LogicalKeyboardKey.arrowDown);
        await press(LogicalKeyboardKey.arrowRight);
        await press(LogicalKeyboardKey.arrowRight);
        await press(activate);
        if (scenario == 'submission') {
          await press(LogicalKeyboardKey.arrowRight);
          await press(LogicalKeyboardKey.arrowRight);
          await press(activate);
          final guidance = find.textContaining(
            'Couldn’t send subtitle switch. Choose the track again. (OS829)',
          );
          expect(guidance.hitTestable(), findsOneWidget);
          session.tick(2);
          await tester.pumpAndSettle();
          expect(guidance.hitTestable(), findsOneWidget);
          expect(session.submissions, 1);
          await press(LogicalKeyboardKey.arrowRight);
          await press(LogicalKeyboardKey.arrowRight);
          await capture('-focused');
          await press(activate);
          expect(session.submissions, 2);
          expect(guidance.hitTestable(), findsOneWidget);
          await back();
          await back();
          await back();
          await closed;
          return;
        }
        if (scenario == 'embedded-switch') {
          expect(
            find
                .textContaining(
                  'Subtitle switch rejected. Choose another track. (OS826)',
                )
                .hitTestable(),
            findsOneWidget,
          );
          await capture('-rejected');
          session.trackProblem = TrackResult.subtitleUnconfirmed;
          session.tick(2);
          await tester.pumpAndSettle();
          expect(
            find
                .textContaining(
                  'Subtitle switch not confirmed. Check the current track. (OS827)',
                )
                .hitTestable(),
            findsOneWidget,
          );
          await press(LogicalKeyboardKey.arrowRight);
          await capture('-unconfirmed');
          session.trackProblem = TrackResult.subtitleRejected;
          session.pauseProblem = TrackResult.pauseRejected;
          session.tick(3);
          await tester.pumpAndSettle();
          expect(
            find
                .textContaining(
                  '(OS826) Couldn’t pause. Try Pause again. (OS830)',
                )
                .hitTestable(),
            findsOneWidget,
          );
          await capture('-pause');
          session.trackProblem = null;
          session.pauseProblem = TrackResult.resumeRejected;
          session.tick(4);
          await tester.pumpAndSettle();
          expect(
            find
                .textContaining('Couldn’t resume. Try Resume again. (OS831)')
                .hitTestable(),
            findsOneWidget,
          );
          await capture('-resume');
          expect(tester.element(find.text('Picture')), same(picture));
          await back();
          await back();
          await back();
          await closed;
          return;
        }
        if (privateFile) {
          expect(
            find.textContaining('Search again. (OS834)').hitTestable(),
            findsOneWidget,
          );
          expect(
            find.text('Search OpenSubtitles').hitTestable(),
            findsOneWidget,
          );
          await capture('-recover');
        } else if (restoring) {
          expect(find.text('Subtitles off'), findsOneWidget);
          expect(
            find.textContaining('Search again. (OS818)').hitTestable(),
            findsOneWidget,
          );
          expect(
            find.text('Search OpenSubtitles').hitTestable(),
            findsOneWidget,
          );
          await capture('-recover');
          session.restoreFailures = (
            audio: TrackResult.unsupported,
            subtitle: null,
          );
          session.tick(3);
          await tester.pumpAndSettle();
          final audio = find.textContaining(
            'Couldn’t restore audio. Track unavailable. Choose another track. (TRACK-107)',
          );
          expect(audio.hitTestable(), findsOneWidget);
          expect(
            find.textContaining('Search again. (OS818)').hitTestable(),
            findsOneWidget,
          );
          await capture('-audio');
          session.restoreFailures = null;
          session.savedProblem = SubtitleSearchProblem.saveChoiceStorage;
          session.tick(3);
          await tester.pumpAndSettle();
          expect(audio, findsNothing);
          expect(
            find.textContaining('Check storage and select again. (OS915)'),
            findsOneWidget,
          );
          for (final (issue, stage, guidance) in [
            (
              SubtitleSearchProblem.archiveCleanup,
              'cleanup',
              'Selection saved. Could not remove the old file. Check storage. (OS920)',
            ),
            (
              SubtitleSearchProblem.archiveWrite,
              'write',
              'Selection saved. Could not keep the file. Check storage and search again. (OS921)',
            ),
          ]) {
            session.savedProblem = issue;
            session.tick(4);
            await tester.pumpAndSettle();
            expect(find.textContaining(guidance).hitTestable(), findsOneWidget);
            expect(find.textContaining('preference not saved'), findsNothing);
            await capture('-$stage');
          }
          session.savedProblem = null;
        } else {
          expect(find.text('No embedded subtitles'), findsOneWidget);
        }
        await press(activate);
        expect(find.text('Luma 7Q'), findsOneWidget);
        expect(find.text(local ? 'de' : 'fr'), findsOneWidget);
        if (tv) {
          expect(find.text('0'), findsOneWidget);
          expect(find.text('2'), findsOneWidget);
          expect(find.text('Arc A7'), findsOneWidget);
        } else {
          expect(find.text('2024'), findsOneWidget);
        }
        expect(directory.queries, isEmpty);
        if (scenario == 'unavailable') {
          expect(
            find.textContaining('unavailable in this build'),
            findsOneWidget,
          );
          expect(find.textContaining('(OS601)').hitTestable(), findsOneWidget);
          expect(find.text('Back to tracks').hitTestable(), findsOneWidget);
          expect(
            tester
                .widgetList<GcTextField>(find.byType(GcTextField))
                .every((field) => field.onChanged == null),
            isTrue,
          );
          await capture();
          await back();
          expect(find.text('No embedded subtitles'), findsOneWidget);
          await press(activate);
          expect(find.text('Back to tracks'), findsOneWidget);
          await press(activate);
          await back();
          await back();
          await back();
          await closed;
          return;
        }
        if (scenario == 'language') {
          await capture('-prefill');
          if (tv) {
            await press(LogicalKeyboardKey.arrowDown);
            await press(LogicalKeyboardKey.arrowDown);
            expect(tester.testTextInput.editingState?['text'], 'de');
            tester.testTextInput.enterText('it');
            await press(LogicalKeyboardKey.arrowUp);
            await press(LogicalKeyboardKey.arrowUp);
          } else {
            await tester.enterText(find.byType(GcTextField).at(1), 'it');
          }
          deviceLanguage = 'nl';
          session.tick(3);
          await tester.pumpAndSettle();
          expect(find.text('it'), findsOneWidget);
          expect(directory.queries, isEmpty);
          if (tv) {
            await press(activate);
          } else {
            await tester.tap(find.text('Search'));
            await tester.pumpAndSettle();
          }
          expect(directory.queries.single.language, 'it');
          directory.replies.single.complete([]);
          await tester.pumpAndSettle();
          expect(find.textContaining('(OS607)'), findsOneWidget);
          await back();
          expect(find.text('No embedded subtitles'), findsOneWidget);
          await press(activate);
          expect(find.text('nl'), findsOneWidget);
          expect(directory.queries, hasLength(1));
          await capture('-reopened');
          await back();
          await back();
          await back();
          await back();
          await closed;
          expect(session.starts, 1);
          return;
        }
        await press(activate);
        expect(directory.queries.single.language, 'fr');
        expect(directory.queries.single.feedLabel, isNull);
        if (privateFile) {
          final replacement = SubtitleFile(directory.queries.single);
          directory.replies.single.complete([replacement]);
          await tester.pumpAndSettle();
          expect(find.text('Choose file 1').hitTestable(), findsOneWidget);
          expect(chosen, isEmpty);
          await press(activate);
          expect(chosen, [same(replacement)]);
          expect(tester.element(find.text('Picture')), same(picture));
          expect(session.starts, 1);
          await back();
          await closed;
          return;
        }
        if (scenario == 'retry') {
          final oldReply = directory.replies.single;
          await press(activate);
          expect(directory.cancelled, 1);
          oldReply.complete([SubtitleFile(directory.queries.single)]);
          await tester.pumpAndSettle();
          expect(find.text('Choose file 1'), findsNothing);
          for (final (error, guidance) in [
            (
              SubtitleSearchProblem.expired,
              'Reconnect OpenSubtitles in Settings. (OS608)',
            ),
            (SubtitleSearchProblem.quota, 'Try again later. (OS609)'),
            (
              SubtitleSearchProblem.searchPrivate,
              'Search results contained private data. Try again later. (OS615)',
            ),
            (
              SubtitleSearchProblem.forbidden,
              'OpenSubtitles denied this search. Check account access in Settings. (OS616)',
            ),
            (
              SubtitleSearchProblem.server,
              'OpenSubtitles had a server error. Try again later. (OS617)',
            ),
            (
              SubtitleSearchProblem.redirect,
              'OpenSubtitles redirected the search. Go back and try later. (OS618)',
            ),
            (
              SubtitleSearchProblem.notConnected,
              'Connect OpenSubtitles in Settings, then search again. (OS613)',
            ),
            (
              SubtitleSearchProblem.sessionChanged,
              'Check Settings and search again. (OS614)',
            ),
            (
              SubtitleSearchProblem.sessionInaccessible,
              'Unlock secure storage and search again. (OS621)',
            ),
            (
              SubtitleSearchProblem.sessionDenied,
              'Allow secure storage access and search again. (OS622)',
            ),
            (
              SubtitleSearchProblem.sessionStorage,
              'Check secure storage and try again. (OS623)',
            ),
            (
              SubtitleSearchProblem.sessionInvalid,
              'Reconnect or disconnect OpenSubtitles in Settings. (OS624)',
            ),
            (
              SubtitleSearchProblem.sessionCleanup,
              'Finish resetting Guidecast before signing in again. (OS625)',
            ),
            (
              SubtitleSearchProblem.sessionClosed,
              'Reopen Guidecast and try again. (OS626)',
            ),
            (
              SubtitleSearchProblem.sessionUnknown,
              'Cannot check OpenSubtitles sign-in. Try again later. (OS629)',
            ),
            (
              SubtitleSearchProblem.archiveCheckBusy,
              'Subtitle storage is busy. Search again shortly. (OS632)',
            ),
            (
              SubtitleSearchProblem.archiveCheckStorage,
              'Cannot check saved subtitle access. Reopen Guidecast and retry. (OS635)',
            ),
            (
              SubtitleSearchProblem.offline,
              'Check your connection and try again. (OS610)',
            ),
            (
              StateError('synthetic internal detail'),
              'Search failed. Try again later. (OS699)',
            ),
          ]) {
            await press(activate);
            directory.replies.last.completeError(error);
            await tester.pumpAndSettle();
            expect(find.textContaining(guidance), findsOneWidget);
            if (error == SubtitleSearchProblem.forbidden ||
                error == SubtitleSearchProblem.server ||
                error == SubtitleSearchProblem.redirect) {
              expect(
                find.textContaining(guidance).hitTestable(),
                findsOneWidget,
              );
              await capture('-${(error as SubtitleSearchProblem).code}');
            }
            if (error == SubtitleSearchProblem.searchPrivate) {
              expect(
                find.textContaining(guidance).hitTestable(),
                findsOneWidget,
              );
              await capture('-private');
            }
            if (error == SubtitleSearchProblem.archiveCheckStorage) {
              expect(
                find.textContaining(guidance).hitTestable(),
                findsOneWidget,
              );
              await capture('-archive');
            }
            expect(
              find.textContaining('synthetic internal detail'),
              findsNothing,
            );
          }
          await press(activate);
          await tester.pump(const Duration(seconds: 16));
          await tester.pumpAndSettle();
          expect(
            find.textContaining('Search timed out. Try again. (OS612)'),
            findsOneWidget,
          );
          await press(activate);
          final finalReply = directory.replies.last;
          await back();
          finalReply.complete([SubtitleFile(directory.queries.last)]);
          await tester.pumpAndSettle();
          expect(find.text('No embedded subtitles'), findsOneWidget);
          expect(chosen, isEmpty);
          await back();
          await back();
          await back();
          await closed;
          return;
        }
        if (scenario == 'relock') {
          allowed = false;
          session.access.add(null);
          await tester.pumpAndSettle();
          expect(directory.cancelled, 1);
          directory.replies.single.complete([
            SubtitleFile(directory.queries.single),
          ]);
          await tester.pumpAndSettle();
          expect(find.textContaining('Luma'), findsNothing);
          expect(find.text('Search OpenSubtitles'), findsNothing);
          expect(chosen, isEmpty);
          await closed;
          return;
        }
        if (downloading) {
          final query = directory.queries.single;
          final file = SubtitleFile(query);
          Future<void> choose() async {
            final before = downloads.length;
            directory.replies.last.complete([file, SubtitleFile(query)]);
            await tester.pumpAndSettle();
            expect(downloads, hasLength(before));
            await press(activate);
            expect(downloads, hasLength(before + 1));
            expect(downloads.last, same(file));
            expect(find.text('Cancel download').hitTestable(), findsOneWidget);
            expect(
              find.text('Downloading subtitles…').hitTestable(),
              findsOneWidget,
            );
            expect(find.text('Choose file 1'), findsNothing);
          }

          await choose();
          if (scenario == 'download-relock') {
            allowed = false;
            session.access.add(null);
            await tester.pumpAndSettle();
            expect(cancellations, 1);
            download.complete(() => chosen.add(file));
            await tester.pumpAndSettle();
            expect(chosen, isEmpty);
            expect(find.textContaining('Luma'), findsNothing);
            expect(find.text('Search OpenSubtitles'), findsNothing);
            await closed;
            return;
          }
          if (scenario == 'download-back') {
            await back();
            download.complete(() => chosen.add(file));
            await tester.pumpAndSettle();
            expect(cancellations, 1);
            expect(chosen, isEmpty);
            expect(find.text('No embedded subtitles'), findsOneWidget);
            await back();
            await back();
            await back();
            await closed;
            return;
          }
          await capture('-pending');
          final late = download;
          await press(activate);
          expect(cancellations, 1);
          await press(activate);
          await choose();
          late.complete(() => chosen.add(file));
          await tester.pump(const Duration(seconds: 16));
          await tester.pumpAndSettle();
          expect(cancellations, 2);
          download.complete(() => chosen.add(file));
          await tester.pumpAndSettle();
          expect(chosen, isEmpty);
          expect(
            find
                .textContaining('Download timed out. Search again. (OS714)')
                .hitTestable(),
            findsOneWidget,
          );

          for (final (error, guidance) in [
            (
              SubtitleSearchProblem.downloadExpired,
              'Sign-in expired. Reconnect OpenSubtitles in Settings, then search again and choose a file. (OS710)',
            ),
            (
              SubtitleSearchProblem.downloadQuota,
              'Download limit reached. Try again later. (OS711)',
            ),
            (
              SubtitleSearchProblem.downloadOffline,
              'Check your connection and search again. (OS712)',
            ),
            (
              SubtitleSearchProblem.downloadMissing,
              'Search for another file. (OS713)',
            ),
            (
              SubtitleSearchProblem.downloadSize,
              'Search for a smaller file. (OS715)',
            ),
            (
              SubtitleSearchProblem.downloadEmpty,
              'Download was empty. Search for another file. (OS716)',
            ),
            (
              SubtitleSearchProblem.downloadInvalid,
              'Invalid download data. Search for another file. (OS717)',
            ),
            (
              SubtitleSearchProblem.downloadPrivate,
              'Download contained private data. Search for another file. (OS720)',
            ),
            (
              SubtitleSearchProblem.downloadInterrupted,
              'Check your connection and search again. (OS718)',
            ),
            (
              StateError('synthetic private detail'),
              'Download failed. Search again to try another file. (OS719)',
            ),
          ]) {
            await press(activate);
            await choose();
            download.completeError(error);
            await tester.pumpAndSettle();
            expect(find.textContaining(guidance).hitTestable(), findsOneWidget);
            if (error == SubtitleSearchProblem.downloadPrivate) {
              await capture('-private');
            }
            expect(
              find.textContaining('synthetic private detail'),
              findsNothing,
            );
          }
          await capture('-failure');
          expect(chosen, isEmpty);
          await press(activate);
          await choose();
          session.tick(8);
          await tester.pumpAndSettle();
          download.complete(() => chosen.add(file));
          await tester.pumpAndSettle();
          expect(chosen, [same(file)]);
          expect(tester.element(find.text('Picture')), same(picture));
          expect(session.starts, 1);
          await back();
          await closed;
          return;
        }
        directory.replies.single.complete([]);
        await tester.pumpAndSettle();
        expect(find.textContaining('(OS607)'), findsOneWidget);
        if (tv) {
          await press(LogicalKeyboardKey.arrowDown);
          expect(tester.testTextInput.editingState?['text'], 'Luma 7Q');
          tester.testTextInput.enterText('Luma 8Q');
        } else {
          await tester.enterText(find.byType(GcTextField).first, 'Luma 8Q');
        }
        session.tick(3);
        await tester.pumpAndSettle();
        expect(find.text('Luma 8Q'), findsOneWidget);
        if (tv) {
          for (final field in ['fr', '0', '2', 'Arc A7']) {
            await press(LogicalKeyboardKey.arrowDown);
            expect(tester.testTextInput.editingState?['text'], field);
          }
          for (final field in ['2', '0', 'fr', 'Luma 8Q']) {
            await press(LogicalKeyboardKey.arrowUp);
            expect(tester.testTextInput.editingState?['text'], field);
          }
          await press(LogicalKeyboardKey.arrowUp);
          expect(find.text('Search').hitTestable(), findsOneWidget);
          await press(activate);
        } else {
          await tester.tap(find.text('Search'));
          await tester.pumpAndSettle();
        }
        expect(directory.queries, hasLength(2));
        final query = directory.queries.last;
        expect(query.title, 'Luma 8Q');
        expect(query.number, tv ? (0, 2) : null);
        expect(query.episodeTitle, tv ? 'Arc A7' : null);
        expect(query.year, tv ? null : 2024);
        SubtitleFile file(int rate, String name, {bool wrong = false}) =>
            SubtitleFile(
              SubtitleMetadata(
                media,
                query.title,
                language: 'fr',
                framesPerSecond: rate.toDouble(),
                hearingImpaired: rate == 24,
                release: name,
                year: wrong && !tv ? 1980 : query.year,
                number: wrong && tv ? (0, 3) : query.number,
                episodeTitle: query.episodeTitle,
              ),
            );
        final second = file(25, 'Disc 7Q');
        directory.replies.last.complete([
          file(24, 'Mismatch', wrong: true),
          second,
          file(24, 'Web 7Q'),
        ]);
        await tester.pumpAndSettle();
        expect(find.textContaining('Mismatch'), findsNothing);
        expect(find.textContaining('Uncertain'), findsNWidgets(2));
        expect(find.textContaining('Web 7Q · 24 fps'), findsOneWidget);
        expect(find.textContaining('Hearing-impaired'), findsOneWidget);
        expect(find.textContaining('Disc 7Q'), findsOneWidget);
        expect(chosen, isEmpty);
        await capture();
        await press(LogicalKeyboardKey.arrowDown);
        expect(find.text('Choose file 2').hitTestable(), findsOneWidget);
        expect(
          find.textContaining('Disc 7Q · 25 fps').hitTestable(),
          findsOneWidget,
        );
        await capture('-second');
        await press(activate);
        if (empty) {
          expect(find.textContaining('(OS805)').hitTestable(), findsOneWidget);
          expect(find.textContaining('Choose another file.'), findsOneWidget);
          expect(chosen, isEmpty);
          expect(tester.element(find.text('Picture')), same(picture));
          await capture('-failure');
          empty = false;
          await press(activate);
          expect(directory.queries, hasLength(3));
          directory.replies.last.complete([second]);
          await tester.pumpAndSettle();
          expect(find.textContaining('(OS805)'), findsNothing);
          await press(activate);
        }
        expect(chosen, [same(second)]);
        expect(tester.element(find.text('Picture')), same(picture));
        expect(session.starts, 1);
        await back();
        await closed;
      });
    }
  }
}
