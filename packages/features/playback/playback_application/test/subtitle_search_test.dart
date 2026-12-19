import 'dart:async';

import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:test/test.dart';

final class _Player implements OnDemandSession, SubtitlePlaybackAccess {
  bool active = true;
  int checks = 0;
  @override
  bool canSearchSubtitles(int generation) {
    checks++;
    return generation == 7 && active;
  }

  @override
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed) =>
      Stream.value((
        phase: OnDemandPhase.paused,
        position: const Duration(seconds: 9),
        information: PlaybackInformation(7, item.identity, fps: 24),
        duration: null,
        seek: false,
        resumeFailure: null,
      ));
  @override
  void stop() {}
  @override
  TrackResult selectTrack(PlaybackTrack choice) => TrackResult.accepted;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected player command');
}

final class _Directory implements SubtitleDirectory {
  late Completer<List<SubtitleFile>> reply;
  late SubtitleMetadata sent;
  late Future<void> cancellation;
  @override
  Future<List<SubtitleFile>> search(
    SubtitleMetadata query, {
    required Future<void> cancelled,
  }) {
    sent = query;
    cancellation = cancelled;
    reply = Completer();
    return reply.future;
  }
}

const movie = OnDemandTarget('1', '[Arc] Echo 9X [HD]', format: 'mp4');
const id = SubtitleId(SubtitleSource.imdb, 'm9');
const hints = SubtitleMetadata(
  SubtitleMedia.movie,
  'Echo 9X',
  language: 'en',
  feedLabel: 'Arc',
  movieId: id,
  year: 2021,
);
Future<List<SubtitleOffer>?> submit(SubtitleLookup lookup) =>
    lookup.search(title: 'Echo 9X', language: 'fr', year: '2021');

void main() {
  final errors = SubtitleSearchProblem.values;
  test('search and handoff codes are unique', () {
    final codes = errors.map((e) => e.code).toSet();
    expect(codes, hasLength(errors.length));
    expect(
      codes.intersection(
        TrackResult.values.map((e) => e.code).whereType<String>().toSet(),
      ),
      isEmpty,
    );
    expect(
      {for (final error in errors) error: error.code},
      {
        SubtitleSearchProblem.unavailable: 'OS601',
        SubtitleSearchProblem.title: 'OS602',
        SubtitleSearchProblem.language: 'OS603',
        SubtitleSearchProblem.year: 'OS604',
        SubtitleSearchProblem.episode: 'OS605',
        SubtitleSearchProblem.denied: 'OS606',
        SubtitleSearchProblem.empty: 'OS607',
        SubtitleSearchProblem.expired: 'OS608',
        SubtitleSearchProblem.quota: 'OS609',
        SubtitleSearchProblem.offline: 'OS610',
        SubtitleSearchProblem.malformed: 'OS611',
        SubtitleSearchProblem.timeout: 'OS612',
        SubtitleSearchProblem.notConnected: 'OS613',
        SubtitleSearchProblem.sessionChanged: 'OS614',
        SubtitleSearchProblem.searchPrivate: 'OS615',
        SubtitleSearchProblem.forbidden: 'OS616',
        SubtitleSearchProblem.server: 'OS617',
        SubtitleSearchProblem.redirect: 'OS618',
        SubtitleSearchProblem.sessionInaccessible: 'OS621',
        SubtitleSearchProblem.sessionDenied: 'OS622',
        SubtitleSearchProblem.sessionStorage: 'OS623',
        SubtitleSearchProblem.sessionInvalid: 'OS624',
        SubtitleSearchProblem.sessionCleanup: 'OS625',
        SubtitleSearchProblem.sessionClosed: 'OS626',
        SubtitleSearchProblem.sessionUnknown: 'OS629',
        SubtitleSearchProblem.archiveCheckUnknown: 'OS630',
        SubtitleSearchProblem.archiveCheckInvalid: 'OS631',
        SubtitleSearchProblem.archiveCheckBusy: 'OS632',
        SubtitleSearchProblem.archiveCheckClosed: 'OS633',
        SubtitleSearchProblem.archiveCheckFinished: 'OS634',
        SubtitleSearchProblem.archiveCheckStorage: 'OS635',
        SubtitleSearchProblem.archiveCheckMigration: 'OS636',
        SubtitleSearchProblem.unknown: 'OS699',
        SubtitleSearchProblem.stale: 'OS701',
        SubtitleSearchProblem.noReceiver: 'OS702',
        SubtitleSearchProblem.selectionDenied: 'OS703',
        SubtitleSearchProblem.downloadExpired: 'OS710',
        SubtitleSearchProblem.downloadQuota: 'OS711',
        SubtitleSearchProblem.downloadOffline: 'OS712',
        SubtitleSearchProblem.downloadMissing: 'OS713',
        SubtitleSearchProblem.downloadTimeout: 'OS714',
        SubtitleSearchProblem.downloadSize: 'OS715',
        SubtitleSearchProblem.downloadEmpty: 'OS716',
        SubtitleSearchProblem.downloadInvalid: 'OS717',
        SubtitleSearchProblem.downloadInterrupted: 'OS718',
        SubtitleSearchProblem.downloadUnknown: 'OS719',
        SubtitleSearchProblem.downloadPrivate: 'OS720',
        SubtitleSearchProblem.transfer: 'OS799',
        SubtitleSearchProblem.fileSize: 'OS801',
        SubtitleSearchProblem.fileEncoding: 'OS802',
        SubtitleSearchProblem.fileSyntax: 'OS803',
        SubtitleSearchProblem.fileTiming: 'OS804',
        SubtitleSearchProblem.fileEmpty: 'OS805',
        SubtitleSearchProblem.fileText: 'OS806',
        SubtitleSearchProblem.fileStale: 'OS807',
        SubtitleSearchProblem.fileUnsupported: 'OS808',
        SubtitleSearchProblem.fileLimit: 'OS809',
        SubtitleSearchProblem.fileAllocation: 'OS810',
        SubtitleSearchProblem.fileRegistration: 'OS811',
        SubtitleSearchProblem.fileReader: 'OS812',
        SubtitleSearchProblem.fileLoad: 'OS813',
        SubtitleSearchProblem.fileRestoreReader: 'OS814',
        SubtitleSearchProblem.fileTrack: 'OS815',
        SubtitleSearchProblem.fileDelay: 'OS816',
        SubtitleSearchProblem.fileSelection: 'OS817',
        SubtitleSearchProblem.fileUnknown: 'OS899',
        SubtitleSearchProblem.fileMissing: 'OS818',
        SubtitleSearchProblem.fileRead: 'OS819',
        SubtitleSearchProblem.lookupRevoked: 'OS832',
        SubtitleSearchProblem.sourceRetired: 'OS833',
        SubtitleSearchProblem.restorePrivate: 'OS834',
        SubtitleSearchProblem.fileChanged: 'OS822',
        SubtitleSearchProblem.fileUnconfirmed: 'OS823',
        SubtitleSearchProblem.restoreOff: 'OS824',
        SubtitleSearchProblem.restoreOffUnconfirmed: 'OS825',
        SubtitleSearchProblem.readChoiceUnknown: 'OS900',
        SubtitleSearchProblem.readChoiceInvalid: 'OS901',
        SubtitleSearchProblem.readChoiceBusy: 'OS902',
        SubtitleSearchProblem.readChoiceClosed: 'OS903',
        SubtitleSearchProblem.readChoiceFinished: 'OS904',
        SubtitleSearchProblem.readChoiceStorage: 'OS905',
        SubtitleSearchProblem.readChoiceMigration: 'OS906',
        SubtitleSearchProblem.readChoiceDenied: 'OS907',
        SubtitleSearchProblem.saveChoiceUnknown: 'OS910',
        SubtitleSearchProblem.saveChoiceInvalid: 'OS911',
        SubtitleSearchProblem.saveChoiceBusy: 'OS912',
        SubtitleSearchProblem.saveChoiceClosed: 'OS913',
        SubtitleSearchProblem.saveChoiceFinished: 'OS914',
        SubtitleSearchProblem.saveChoiceStorage: 'OS915',
        SubtitleSearchProblem.saveChoiceMigration: 'OS916',
        SubtitleSearchProblem.saveChoiceDenied: 'OS917',
        SubtitleSearchProblem.archiveCleanup: 'OS920',
        SubtitleSearchProblem.archiveWrite: 'OS921',
      },
    );
  });

  final directory = _Directory();
  late WatchOnDemand watch;
  late PlaybackInformation info;
  late SubtitleLookup lookup;
  late _Player player;
  late bool allowed, reject;
  late List<bool Function()> active;
  late List<SubtitleFile> selected;
  Future<PlaybackInformation> start(OnDemandTarget item) async =>
      (await watch.start(item, () => allowed).first).information!;

  setUp(() async {
    player = _Player();
    allowed = true;
    reject = false;
    active = [];
    selected = [];
    watch = WatchOnDemand(
      player,
      subtitles: directory,
      subtitleMetadata: (_) => hints,
      preferredLanguage: 'fr',
      receiveSubtitle:
          (file, {required selection, required generation, required current}) {
            if (reject) throw StateError('internal detail');
            selected.add(file);
            active.add(current);
          },
    );
    info = await start(movie);
    lookup = watch.openSubtitleSearch(info)!;
  });

  test(
    'prefer a configured subtitle language without consulting the device',
    () async {
      watch = WatchOnDemand(
        player,
        preferredLanguage: 'pt-br',
        deviceLanguage: () => fail('Unexpected locale read'),
      );
      info = await start(movie);
      expect(watch.openSubtitleSearch(info)!.initial.language, 'pt-br');
    },
  );

  test(
    'read the device once per new search and ignore unusable languages',
    () async {
      String? code = 'DE';
      var reads = 0;
      watch = WatchOnDemand(
        player,
        deviceLanguage: () {
          reads++;
          return code;
        },
      );
      info = await start(movie);
      expect(reads, 0);
      final first = watch.openSubtitleSearch(info)!;
      expect(first.initial.language, 'de');
      expect(reads, 1);
      code = 'ja';
      expect(first.initial.language, 'de');
      expect(watch.openSubtitleSearch(info)!.initial.language, 'ja');
      expect(reads, 2);
      for (final value in <String?>[
        null,
        '',
        'und',
        'mul',
        'zxx',
        'a/b',
        '12',
        'fr_CA',
      ]) {
        code = value;
        expect(watch.openSubtitleSearch(info)!.initial.language, 'en');
      }
    },
  );

  test(
    'ignore unhelpful settings and keep platform failures private',
    () async {
      for (final preference in ['und-CA', 'ZXX', 'mul', 'mis', 'bad/path']) {
        watch = WatchOnDemand(
          player,
          preferredLanguage: preference,
          deviceLanguage: () => 'nl',
        );
        info = await start(movie);
        expect(watch.openSubtitleSearch(info)!.initial.language, 'nl');
      }
      watch = WatchOnDemand(
        player,
        deviceLanguage: () => throw StateError('synthetic private error'),
      );
      info = await start(movie);
      expect(watch.openSubtitleSearch(info)!.initial.language, 'en');
    },
  );

  Future<List<SubtitleOffer>> results() async {
    final future = submit(lookup);
    directory.reply.complete([SubtitleFile(directory.sent)]);
    return (await future)!;
  }

  test(
    'a remake keeps its own year on restart and retry, never stale hints',
    () async {
      const remake = OnDemandTarget(
        '2',
        '[Arc] Echo 9X [HD]',
        format: 'mp4',
        movieYear: 1982,
      );
      for (final selection in [remake, remake.fromStart(), remake]) {
        final form = watch.openSubtitleSearch(await start(selection))!;
        expect(selection.selectionToken, same(remake.selectionToken));
        expect(form.initial.year, 1982);
        expect(form.initial.movieId, isNull);
        // The rejected hint cannot silently remove part of this title.
        expect(form.initial.title, '[Arc] Echo 9X');
        for (final year in ['1982', '2021', '']) {
          final future = form.search(
            title: form.initial.title,
            language: 'fr',
            year: year,
          );
          final request = directory.sent;
          expect(request.year, int.tryParse(year));
          expect(request.movieId, isNull);
          directory.reply.complete([SubtitleFile(request)]);
          expect((await future)!.single.year, request.year);
        }
      }
    },
  );

  test(
    'a missing movie year stays editable and never carries between tunes',
    () async {
      watch = WatchOnDemand(player, subtitles: directory);
      for (final target in [
        const OnDemandTarget('1', 'Echo', format: 'mp4', movieYear: 2021),
        const OnDemandTarget('2', 'Echo', format: 'mp4'),
        const OnDemandTarget('5', 'Echo', format: 'mp4', movieYear: 99999),
        const OnDemandTarget(
          '3',
          'Echo',
          format: 'mp4',
          movieYear: 2020,
          episode: (id: '4', title: 'Orbit', season: 2, number: 1),
        ),
      ]) {
        final form = watch.openSubtitleSearch(await start(target))!;
        expect(form.initial.year, target.providerId == '1' ? 2021 : null);
      }
    },
  );

  test('prefill and ranking preserve exact file identity across identical alternatives', () async {
    expect(lookup.initial.title, 'Echo 9X');
    expect(lookup.initial.language, 'fr');
    expect(lookup.initial.year, 2021);
    final pending = submit(lookup);
    final request = directory.sent;
    expect(request.movieId, id);
    expect(request.feedLabel, isNull);
    expect(request.framesPerSecond, 24);
    final second = SubtitleFile(request);
    directory.reply.complete([SubtitleFile(request), second]);
    final offers = (await pending)!;
    expect(offers.map((o) => o.review), everyElement(SubtitleReview.tie));
    expect(selected, isEmpty);
    lookup.choose(offers.last);
    expect(selected.single, same(second));
    expect(
      () => lookup.choose(offers.first),
      throwsA(SubtitleSearchProblem.stale),
    );
    lookup.close();
    expect(active.single(), isTrue);
    watch.selectTrack(
      const PlaybackTrack('Off', subtitle: true, selected: false),
    );
    expect(active.single(), isFalse);
  });

  test(
    'observed revocation survives reauthorization and session invalidation',
    () async {
      lookup.choose((await results()).single);
      allowed = false;
      expect(active.single(), isFalse);
      allowed = true;
      expect(active.single(), isFalse);
      lookup.choose((await results()).single);
      watch.episodes.invalidate();
      final checks = player.checks;
      expect(active.last(), isFalse);
      expect(watch.openSubtitleSearch(info), isNull);
      expect(player.checks, checks);
    },
  );

  test(
    'unknown or contradictory episode metadata is never attached to this tune',
    () async {
      const episode = OnDemandTarget(
        '8',
        'Luma',
        format: 'mp4',
        episode: (id: '9', title: 'Echo', season: 1, number: 2),
      );
      for (final number in [(1, 2), (1, 3)]) {
        watch = WatchOnDemand(
          player,
          subtitles: directory,
          subtitleMetadata: (_) => SubtitleMetadata(
            SubtitleMedia.episode,
            'Luma',
            language: 'fr',
            episodeId: id,
            episodeTitle: 'Echo',
            number: number,
          ),
        );
        final info = await start(episode);
        final form = watch.openSubtitleSearch(info)!;
        expect(form.initial.number, (1, 2));
        expect(form.initial.episodeId, number == (1, 2) ? id : null);
      }
    },
  );

  test('no receiver reports the specific handoff problem', () async {
    watch = WatchOnDemand(player, subtitles: directory);
    final info = await start(movie);
    lookup = watch.openSubtitleSearch(info)!;
    final offer = (await results()).single;
    expect(
      () => lookup.choose(offer),
      throwsA(SubtitleSearchProblem.noReceiver),
    );
  });

  test('replacement and stop revoke the previous receiver', () async {
    lookup.choose((await results()).single);
    lookup.choose((await results()).single);
    expect(active.first(), isFalse);
    expect(active.last(), isTrue);
    watch.stop();
    expect(active.last(), isFalse);
    expect(watch.openSubtitleSearch(info), isNull);
  });

  test(
    'a cancelled request cannot displace a newer response or offer',
    () async {
      final old = (await results()).single;
      final pending = submit(lookup);
      final lateReply = directory.reply;
      final signal = directory.cancellation;
      final fresh = (await results()).single;
      await signal;
      expect(await pending, isNull);
      lateReply.completeError(StateError('internal detail'));
      expect(() => lookup.choose(old), throwsA(SubtitleSearchProblem.stale));
      lookup.choose(fresh);
      expect(selected, hasLength(1));
    },
  );

  test(
    'same display identity and generation never revive a previous tune',
    () async {
      final pending = submit(lookup);
      final reply = directory.reply;
      final fresh = await start(
        const OnDemandTarget('2', '[Arc] Echo 9X [HD]', format: 'mp4'),
      );
      expect(await pending, isNull);
      reply.complete([SubtitleFile(directory.sent)]);
      expect(watch.openSubtitleSearch(info), isNull);
      await expectLater(submit(lookup), throwsA(SubtitleSearchProblem.denied));
      expect(watch.openSubtitleSearch(fresh), isNotNull);
      expect(selected, isEmpty);
    },
  );

  for (final pin in [false, true]) {
    test(
      'recheck ${pin ? "PIN" : "tune"} before search, publication and transfer',
      () async {
        void permit(bool value) {
          if (pin) {
            allowed = value;
          } else {
            player.active = value;
          }
        }

        final pending = submit(lookup);
        permit(false);
        directory.reply.complete([SubtitleFile(directory.sent)]);
        await expectLater(pending, throwsA(SubtitleSearchProblem.denied));
        await expectLater(
          submit(lookup),
          throwsA(SubtitleSearchProblem.denied),
        );
        expect(watch.openSubtitleSearch(info), isNull);
        permit(true);
        final offer = (await results()).single;
        permit(false);
        expect(
          () => lookup.choose(offer),
          throwsA(SubtitleSearchProblem.selectionDenied),
        );
        permit(true);
        expect(
          () => lookup.choose(offer),
          throwsA(SubtitleSearchProblem.stale),
        );
        expect(selected, isEmpty);
      },
    );
  }

  test(
    'typed failures are recoverable and transfer errors stay private',
    () async {
      for (final (error, expected) in [
        for (final issue in [
          SubtitleSearchProblem.expired,
          SubtitleSearchProblem.quota,
          SubtitleSearchProblem.forbidden,
          SubtitleSearchProblem.server,
          SubtitleSearchProblem.redirect,
          SubtitleSearchProblem.offline,
        ])
          (issue, issue),
        (TimeoutException('internal detail'), SubtitleSearchProblem.timeout),
        (StateError('internal detail'), SubtitleSearchProblem.unknown),
      ]) {
        final pending = submit(lookup);
        directory.reply.completeError(error);
        await expectLater(pending, throwsA(expected));
      }
      final pending = submit(lookup);
      directory.reply.complete(List.filled(101, SubtitleFile(directory.sent)));
      await expectLater(pending, throwsA(SubtitleSearchProblem.malformed));
      final offer = (await results()).single;
      expect(offer.review, isNull);
      reject = true;
      expect(
        () => lookup.choose(offer),
        throwsA(SubtitleSearchProblem.transfer),
      );
      expect(selected, isEmpty);
      reject = false;
      lookup.choose((await results()).single);
      expect(selected, hasLength(1));
    },
  );

  group('selected download', () {
    late Completer<void Function()> reply;
    late Future<void> signal;
    var attached = 0;
    setUp(() async {
      attached = 0;
      watch = WatchOnDemand(
        player,
        subtitles: directory,
        downloadSubtitle:
            (
              file, {
              required selection,
              required generation,
              required current,
              required cancelled,
            }) {
              expect(selection, same(movie.selectionToken));
              expect(generation, 7);
              expect(current(), isTrue);
              selected.add(file);
              active.add(current);
              signal = cancelled;
              reply = Completer();
              return reply.future;
            },
      );
      info = await start(movie);
      lookup = watch.openSubtitleSearch(info)!;
    });

    test(
      'only one offered object, only once, without an eager fetch',
      () async {
        final search = submit(lookup);
        final second = SubtitleFile(directory.sent);
        directory.reply.complete([SubtitleFile(directory.sent), second]);
        final offers = (await search)!;
        expect(selected, isEmpty);
        final attempt = lookup.chooseAsync(offers.last);
        await expectLater(
          lookup.chooseAsync(offers.first),
          throwsA(SubtitleSearchProblem.stale),
        );
        expect(selected, [same(second)]);
        expect(attached, 0);
        reply.complete(() => attached++);
        expect(await attempt, isTrue);
        expect(attached, 1);
        expect(active.single(), isFalse);
      },
    );

    for (final event in ['cancel', 'back', 'retune', 'stop', 'off', 'search']) {
      test(
        '$event retires an uncooperative download before it can attach',
        () async {
          final attempt = lookup.chooseAsync((await results()).single);
          final lateReply = reply;
          final cancelled = signal;
          switch (event) {
            case 'cancel':
              lookup.cancel();
            case 'back':
              lookup.close();
            case 'retune':
              await start(movie);
            case 'stop':
              watch.stop();
            case 'off':
              watch.selectTrack(
                const PlaybackTrack('Off', subtitle: true, selected: false),
              );
            case 'search':
              await results();
          }
          await cancelled;
          expect(await attempt, isFalse);
          expect(active.first(), isFalse);
          if (event == 'search') {
            final fresh = lookup.chooseAsync((await results()).single);
            reply.complete(() => attached++);
            expect(await fresh, isTrue);
            lateReply.completeError(StateError('private detail'));
            expect(attached, 1);
          } else {
            lateReply.complete(() => attached++);
            await Future<void>.delayed(Duration.zero);
            expect(attached, 0);
          }
        },
      );
    }

    test('access is checked before, during and after download', () async {
      for (final stage in ['during', 'after', 'before']) {
        final offer = (await results()).single;
        if (stage == 'before') allowed = false;
        final attempt = lookup.chooseAsync(offer);
        if (stage == 'during') {
          allowed = false;
          expect(active.last(), isFalse);
          allowed = true;
          expect(active.last(), isFalse);
        }
        if (stage == 'after') player.active = false;
        if (stage != 'before') reply.complete(() => attached++);
        await expectLater(
          attempt,
          throwsA(SubtitleSearchProblem.selectionDenied),
        );
        player.active = true;
      }
      expect(selected, hasLength(2));
      expect(attached, 0);
    });

    test(
      'downloading and attaching have separate redacted fallbacks',
      () async {
        final failure = StateError('private detail');
        final attempt = lookup.chooseAsync((await results()).single);
        reply.completeError(failure);
        await expectLater(
          attempt,
          throwsA(SubtitleSearchProblem.downloadUnknown),
        );
        final retry = lookup.chooseAsync((await results()).single);
        reply.complete(() => throw failure);
        await expectLater(retry, throwsA(SubtitleSearchProblem.fileUnknown));
      },
    );

    test('a native load that stops playback keeps its diagnostic', () async {
      final attempt = lookup.chooseAsync((await results()).single);
      reply.complete(() {
        player.active = false;
        throw SubtitleSearchProblem.fileRestoreReader;
      });
      await expectLater(
        attempt,
        throwsA(SubtitleSearchProblem.fileRestoreReader),
      );
    });
  });
}
