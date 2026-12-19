import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:player_core/player_core.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final class _RejectingPlayer extends SessionPlayer {
  Object? failure;
  int submissions = 0;
  bool captions = false;
  final commands = <(TrackKind, int?)>[];
  int opens = 0;

  @override
  void load(Tune tune, MediaSource source) {
    opens++;
    final id = tune.generation;
    publish(
      TracksChanged(
        id,
        (
          seek: true,
          hardwareDecoding: false,
          audio: const [1, 2],
          subtitles: captions ? const [1] : const [],
        ),
        1,
        captions ? 1 : null,
      ),
    );
    publish(PhaseChanged(id, PlaybackPhase.playing));
    publish(PositionChanged(id, const Duration(seconds: 23)));
    publish(PhaseChanged(id, PlaybackPhase.paused));
  }

  @override
  void release() {}
  @override
  void setPaused(bool paused) => throw StateError('Unexpected pause');
  @override
  void setPosition(Duration position) =>
      expect(position, const Duration(seconds: 23));
  @override
  void setTrack(TrackKind kind, int? id) {
    submissions++;
    commands.add((kind, id));
    if (failure case final reason?) throw reason;
  }
}

final class _Storage implements LocalDatabase {
  Object? readError, saveError;
  Duration stored = Duration.zero;
  @override
  Stream<DatabaseChange> get changes => const Stream.empty();
  @override
  bool visibleMovie(String id, String title) => true;
  @override
  late final subtitleOffsets = SubtitleOffsets(
    read: (_) {
      if (readError case final error?) throw error;
      return stored;
    },
    save: (_, value) {
      if (saveError case final error?) throw error;
      stored = value;
      return true;
    },
  );
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected storage call');
}

final class _TimedPlayer extends _RejectingPlayer implements SubtitleTiming {
  String? fingerprint;
  Duration offset = Duration.zero;
  Object? problem;
  late TracksChanged snapshot;
  @override
  void load(Tune tune, MediaSource source) {
    super.load(tune, source);
    selectSubtitle(tune.generation, 1);
  }

  void selectSubtitle(int generation, int? id) {
    snapshot = TracksChanged(
      generation,
      (
        seek: true,
        hardwareDecoding: false,
        audio: const [1],
        subtitles: const [1, 2],
      ),
      1,
      id,
      subtitleFingerprint: id == null ? null : fingerprint,
    );
    publish(snapshot);
  }

  @override
  Duration subtitleOffset({required TracksChanged expected}) {
    expect(expected, same(snapshot));
    if (problem case final error?) throw error;
    return offset;
  }

  @override
  void setSubtitleOffset(Duration value, {required TracksChanged expected}) {
    expect(expected, same(snapshot));
    if (problem case final error?) throw error;
    offset = value;
  }
}

final class _Receiver extends _TimedPlayer implements SubtitleAttachment {
  Object? error;
  var loaded = 0;
  @override
  void attachSubtitle(
    SubtitleDocument file, {
    required TracksChanged expected,
  }) {
    expect(expected, same(snapshot));
    if (error case final failure?) throw failure;
    loaded++;
    selectSubtitle(snapshot.generation, 2);
  }
}

void main() {
  test('prepared files recheck tune and access and retain the prior track on failure', () async {
    final db = _Storage();
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
    );
    final player = _Receiver();
    addTearDown(player.dispose);
    final session = XtreamOnDemandSession(player, db, vault, OriginPolicy());
    addTearDown(session.stop);
    const movie = OnDemandTarget('1', 'Movie', format: 'mp4');
    final progress = <OnDemandProgress>[];
    var allowed = true;
    final subscription = session
        .play(movie, () => allowed)
        .listen(progress.add);
    addTearDown(subscription.cancel);
    await Future<void>.delayed(Duration.zero);
    final id = player.snapshot.generation, token = movie.selectionToken;
    final file = SubtitleFile(
      const SubtitleMetadata(SubtitleMedia.movie, 'Movie', language: 'en'),
    );
    final valid = Uint8List.fromList(
      utf8.encode('1\n00:00:01,000 --> 00:00:05,000\nTest\n'),
    );
    var current = true;
    var reads = 0;
    Uint8List? Function() supply = () => valid;
    final receiver = session.preparedSubtitles((result) {
      expect(result, same(file));
      reads++;
      return supply();
    });
    void choose({Object? item, int? generation}) => receiver(
      file,
      selection: item ?? token,
      generation: generation ?? id,
      current: () => current,
    );
    expect(
      () => choose(item: Object()),
      throwsA(SubtitleSearchProblem.fileStale),
    );
    expect(
      () => choose(generation: id + 1),
      throwsA(SubtitleSearchProblem.fileStale),
    );
    current = false;
    expect(choose, throwsA(SubtitleSearchProblem.selectionDenied));
    expect(reads, 0);
    current = true;
    supply = () => null;
    expect(choose, throwsA(SubtitleSearchProblem.fileMissing));
    supply = () => throw StateError('private marker');
    expect(choose, throwsA(SubtitleSearchProblem.fileRead));
    supply = () => Uint8List(0);
    expect(choose, throwsA(SubtitleSearchProblem.fileEmpty));
    supply = () {
      current = false;
      return valid;
    };
    expect(choose, throwsA(SubtitleSearchProblem.selectionDenied));
    current = true;
    supply = () => valid;
    for (final (failure, issue) in <(Object, SubtitleSearchProblem)>[
      (SubtitleLoadFailure.size, SubtitleSearchProblem.fileSize),
      (SubtitleLoadFailure.encoding, SubtitleSearchProblem.fileEncoding),
      (SubtitleLoadFailure.syntax, SubtitleSearchProblem.fileSyntax),
      (SubtitleLoadFailure.timing, SubtitleSearchProblem.fileTiming),
      (SubtitleLoadFailure.empty, SubtitleSearchProblem.fileEmpty),
      (SubtitleLoadFailure.text, SubtitleSearchProblem.fileText),
      (SubtitleLoadFailure.stale, SubtitleSearchProblem.fileStale),
      (SubtitleLoadFailure.unsupported, SubtitleSearchProblem.fileUnsupported),
      (SubtitleLoadFailure.limit, SubtitleSearchProblem.fileLimit),
      (SubtitleLoadFailure.allocation, SubtitleSearchProblem.fileAllocation),
      (
        SubtitleLoadFailure.registration,
        SubtitleSearchProblem.fileRegistration,
      ),
      (SubtitleLoadFailure.reader, SubtitleSearchProblem.fileReader),
      (SubtitleLoadFailure.load, SubtitleSearchProblem.fileLoad),
      (
        SubtitleLoadFailure.restoreReader,
        SubtitleSearchProblem.fileRestoreReader,
      ),
      (SubtitleLoadFailure.track, SubtitleSearchProblem.fileTrack),
      (SubtitleLoadFailure.delay, SubtitleSearchProblem.fileDelay),
      (SubtitleLoadFailure.selection, SubtitleSearchProblem.fileSelection),
      (SubtitleLoadFailure.unknown, SubtitleSearchProblem.fileUnknown),
      (StateError('private marker'), SubtitleSearchProblem.fileUnknown),
    ]) {
      player.error = failure;
      expect(choose, throwsA(issue));
      expect(issue.toString(), isNot(contains('private marker')));
    }
    expect(player.snapshot.subtitle, 1);
    expect(player.loaded, 0);
    player.error = null;
    choose();
    await Future<void>.delayed(Duration.zero);
    expect(player.loaded, 1);
    expect(player.snapshot.subtitle, 2);
    expect(progress.last.phase, OnDemandPhase.paused);
    expect(player.opens, 1);
    supply = () {
      allowed = false;
      return valid;
    };
    expect(choose, throwsA(SubtitleSearchProblem.selectionDenied));
    expect(player.loaded, 1);
  });
  test('read and save failures preserve their stage without exposing data or stopping playback', () async {
    final db = _Storage();
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
    );
    final player = _TimedPlayer()..fingerprint = 'a' * 64;
    addTearDown(player.dispose);
    final session = XtreamOnDemandSession(player, db, vault, OriginPolicy());
    addTearDown(session.stop);
    final progress = <OnDemandProgress>[];
    final subscription = session
        .play(const OnDemandTarget('1', 'Movie', format: 'mp4'), () => true)
        .listen(progress.add);
    addTearDown(subscription.cancel);
    await Future<void>.delayed(Duration.zero);
    PlaybackTrack current() =>
        progress.last.information!.tracks!.singleWhere((t) => t.canTime);
    final generation = player.snapshot.generation;
    Future<void> reselect() async {
      player.selectSubtitle(generation, null);
      player.selectSubtitle(generation, 1);
      await Future<void>.delayed(Duration.zero);
    }

    for (final (error, suffix) in [
      (DatabaseFailure.invalid, '01'),
      (DatabaseFailure.busy, '02'),
      (DatabaseFailure.closed, '03'),
      (DatabaseFailure.finished, '04'),
      (DatabaseFailure.storage, '05'),
      (DatabaseFailure.migration, '06'),
      (StateError('synthetic-private-marker'), '00'),
    ]) {
      db.readError = error;
      await reselect();
      final read = session.timing(current(), null);
      expect(read.problem?.code, 'TIME-2$suffix');
      expect(read.toString(), isNot(contains('synthetic-private-marker')));
      db.readError = null;
      await reselect();
      expect(session.timing(current(), null).problem, isNull);
      db.saveError = error;
      const applied = Duration(milliseconds: 100);
      final saved = session.timing(current(), applied);
      expect(saved.problem?.code, 'TIME-3$suffix');
      expect(saved.toString(), isNot(contains('synthetic-private-marker')));
      expect(player.offset, applied);
      player.selectSubtitle(generation, 1);
      await Future<void>.delayed(Duration.zero);
      expect(session.timing(current(), null).problem?.code, 'TIME-3$suffix');
      expect(player.offset, applied);
      expect(db.stored, Duration.zero);
      db.saveError = null;
      expect(session.timing(current(), Duration.zero).problem, isNull);
    }
    expect(player.opens, 1);
    expect(progress.last.phase, OnDemandPhase.paused);
  });

  test('only the active authorised subtitle can change timing, with fixed failure codes', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Movie')])
      ..commit();
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
    );
    final player = _TimedPlayer();
    addTearDown(player.dispose);
    final session = XtreamOnDemandSession(player, db, vault, OriginPolicy());
    addTearDown(session.stop);
    var allowed = true;
    final progress = <OnDemandProgress>[];
    const movie = OnDemandTarget('1', 'Movie', format: 'mp4');
    final subscription = session
        .play(movie, () => allowed)
        .listen(progress.add);
    addTearDown(subscription.cancel);
    await Future<void>.delayed(Duration.zero);
    // Timing support alone must never spend a download.
    var requested = false;
    final download = session.downloadedSubtitles((file, {required cancelled}) {
      requested = true;
      return const Stream.empty();
    });
    await expectLater(
      download(
        SubtitleFile(
          const SubtitleMetadata(SubtitleMedia.movie, 'Movie', language: 'en'),
        ),
        selection: movie.selectionToken,
        generation: player.snapshot.generation,
        current: () => true,
        cancelled: Completer<void>().future,
      ),
      throwsA(SubtitleSearchProblem.fileUnsupported),
    );
    expect(requested, isFalse);
    final tracks = progress.last.information!.tracks!;
    final selected = tracks.singleWhere((track) => track.canTime);
    const correction = Duration(milliseconds: 100);
    expect(session.timing(selected, correction).offset, correction);
    expect(
      session.timing(tracks.last, Duration.zero).problem?.code,
      'TIME-101',
    );
    for (final entry in <Object, String>{
      SubtitleTimingFailure.invalidOffset: 'TIME-104',
      SubtitleTimingFailure.rejected: 'TIME-105',
      SubtitleTimingFailure.restore: 'TIME-106',
      PlayerFailure.cancelled: 'TIME-101',
      PlayerFailure.unsupported: 'TIME-102',
      StateError('synthetic-private-marker'): 'TIME-199',
    }.entries) {
      player.problem = entry.key;
      final write =
          entry.key == SubtitleTimingFailure.invalidOffset ||
          entry.key == SubtitleTimingFailure.rejected;
      final failure = session.timing(selected, write ? Duration.zero : null);
      expect(failure.problem?.code, entry.value);
      expect(failure.toString(), isNot(contains('synthetic-private-marker')));
    }
    player.problem = null;
    player.failure = SubtitleTimingFailure.rejected;
    expect(session.selectTrack(tracks.last).code, 'TRACK-123');
    expect(session.canSearchSubtitles(player.snapshot.generation), isTrue);
    expect(session.canSearchSubtitles(player.snapshot.generation + 1), isFalse);
    allowed = false;
    expect(session.timing(selected, Duration.zero).problem?.code, 'TIME-103');
    allowed = true;
    final generation = player.snapshot.generation;
    player.publish(PhaseChanged(generation, PlaybackPhase.buffering));
    await Future<void>.delayed(Duration.zero);
    expect(session.timing(selected, Duration.zero).problem?.code, 'TIME-102');
    player.publish(
      TracksChanged(
        generation,
        player.snapshot.capabilities,
        1,
        null,
        subtitleKnown: false,
      ),
    );
    player.publish(PhaseChanged(generation, PlaybackPhase.playing));
    await Future<void>.delayed(Duration.zero);
    final uncertain = progress.last.information!.tracks!.where(
      (track) => track.subtitle,
    );
    expect(uncertain, isNotEmpty);
    expect(uncertain.any((track) => track.selected || track.canTime), isFalse);
    expect(session.timing(selected, Duration.zero).problem?.code, 'TIME-101');
    player.selectSubtitle(generation, null);
    await Future<void>.delayed(Duration.zero);
    expect(
      progress.last.information!.tracks!.where((track) => track.canTime),
      isEmpty,
    );
    expect(session.timing(selected, Duration.zero).problem?.code, 'TIME-101');
    expect(player.offset, correction);
    expect(player.opens, 1);
    allowed = false;
    expect(session.canSearchSubtitles(generation), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(progress.last.phase, OnDemandPhase.denied);
  });

  for (final (failure, expected) in [
    (PlayerFailure.unsupported, TrackResult.unsupported),
    (StateError('private-driver-marker'), TrackResult.unknown),
  ]) {
    test(
      'rejected Off preserves selection and preference, reports ${expected.code} until confirmed',
      () async {
        final db = MemoryDatabase();
        addTearDown(db.close);
        db.beginSection(LibraryKind.movies)
          ..stage([ListingRow('1', 'Movie')])
          ..commit();
        final vault = FakeVaultStore().open(VaultAccount.generate());
        addTearDown(vault.close);
        await vault.replace(
          ProviderCredentials(
            'https://example.invalid',
            'synthetic',
            'fixture',
          ),
        );
        final player = _RejectingPlayer()
          ..captions = true
          ..failure = failure;
        final saved = <ResumeTracks>[];
        var subtitle = 'off';
        addTearDown(player.dispose);
        final session = XtreamOnDemandSession(
          player,
          db,
          vault,
          OriginPolicy(),
          beginHistory: (_) => (
            resume: const Duration(seconds: 23),
            tracks: (audio: null, subtitle: subtitle),
            rememberTracks: saved.add,
            observe: (_, _) {},
            flush: () {},
            finish: (_) {},
          ),
        );
        addTearDown(session.stop);
        const item = OnDemandTarget('1', 'Movie', format: 'mp4');
        final progress = <OnDemandProgress>[];
        final events = session.play(item, () => true).listen(progress.add);
        addTearDown(events.cancel);
        await Future<void>.delayed(Duration.zero);
        final paused = progress.last;
        expect(paused.phase, OnDemandPhase.paused);
        expect(paused.position, const Duration(seconds: 23));
        expect(paused.resumeFailure, isNull);
        expect(paused.information!.restoreFailures, (
          audio: null,
          subtitle: expected,
        ));
        expect(
          paused.information!.restoreFailures.toString(),
          isNot(contains('private-driver-marker')),
        );
        expect(saved, isEmpty);
        expect(player.commands, [(TrackKind.subtitle, null)]);
        final tracks = paused.information!.tracks!;
        expect(tracks.last.selected, isTrue);
        expect(
          tracks
              .singleWhere((choice) => choice.label == 'Subtitles off')
              .selected,
          isFalse,
        );
        player.failure = null;
        // Confirming the current selection may produce no new driver event.
        expect(session.selectTrack(tracks.last), TrackResult.accepted);
        await Future<void>.delayed(Duration.zero);
        expect(progress.last.information!.restoreFailures, isNull);
        expect(saved.single.subtitle, isNot('off'));
        // A missing match on the next tune is silent and sends no command.
        subtitle = '987';
        final next = await session
            .play(item, () => true)
            .firstWhere((e) => e.phase == OnDemandPhase.paused);
        expect(next.information!.restoreFailures, isNull);
        expect(next.information!.tracks!.last.selected, isTrue);
        expect(player.commands, [
          (TrackKind.subtitle, null),
          (TrackKind.subtitle, 1),
        ]);
        expect(saved, hasLength(1));
      },
    );
  }

  test('track failure codes preserve cause without exception text or optimistic progress', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Movie')])
      ..commit();
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
    );
    final player = _RejectingPlayer();
    addTearDown(player.dispose);
    final saved = <ResumeTracks>[];
    final session = XtreamOnDemandSession(
      player,
      db,
      vault,
      OriginPolicy(),
      beginHistory: (_) => (
        resume: null,
        tracks: (audio: null, subtitle: null),
        rememberTracks: saved.add,
        observe: (_, _) {},
        flush: () {},
        finish: (_) {},
      ),
    );
    addTearDown(session.stop);
    var allowed = true;
    final progress = <OnDemandProgress>[];
    final subscription = session
        .play(const OnDemandTarget('1', 'Movie', format: 'mp4'), () => allowed)
        .listen(progress.add);
    addTearDown(subscription.cancel);
    await Future<void>.delayed(Duration.zero);
    final before = progress.last;
    final tracks = before.information!.tracks!;
    expect(before.phase, OnDemandPhase.paused);
    expect(before.position, const Duration(seconds: 23));
    expect(tracks.first.selected, isTrue);
    expect(tracks.last.selected, isFalse);
    const marker = 'synthetic-private-marker';
    final cases = <Object, String>{
      PlayerFailure.cancelled: 'TRACK-104',
      PlayerFailure.closed: 'TRACK-105',
      PlayerFailure.unavailable: 'TRACK-106',
      PlayerFailure.unsupported: 'TRACK-107',
      PlayerFailure.refused: 'TRACK-108',
      PlayerFailure.redirectBlocked: 'TRACK-109',
      PlayerFailure.providerLimit: 'TRACK-110',
      PlayerFailure.serverRejected: 'TRACK-111',
      PlayerFailure.authentication: 'TRACK-112',
      PlayerFailure.transport: 'TRACK-113',
      PlayerFailure.decode: 'TRACK-114',
      PlayerFailure.source: 'TRACK-115',
      PlayerFailure.videoRegistry: 'TRACK-116',
      PlayerFailure.videoContext: 'TRACK-117',
      PlayerFailure.videoTexture: 'TRACK-118',
      PlayerFailure.videoRenderer: 'TRACK-119',
      PlayerFailure.videoSurface: 'TRACK-120',
      PlayerFailure.videoDraw: 'TRACK-121',
      PlayerFailure.videoConversion: 'TRACK-124',
      PlayerFailure.videoOutput: 'TRACK-122',
      PlayerFailure.subtitleOff: 'OS820',
      PlayerFailure.subtitleOffUnconfirmed: 'OS821',
      PlayerFailure.subtitleTimeout: 'OS828',
      StateError(marker): 'TRACK-199',
    };
    expect(
      cases.keys.whereType<PlayerFailure>(),
      unorderedEquals(PlayerFailure.values),
    );
    for (final entry in cases.entries) {
      player.failure = entry.key;
      final result = session.selectTrack(tracks.last);
      expect(result.code, entry.value);
      expect(result.toString(), isNot(contains(marker)));
    }
    allowed = false;
    expect(session.selectTrack(tracks.last).code, 'TRACK-102');
    await Future<void>.delayed(Duration.zero);
    expect(progress.last, before);
    expect(player.opens, 1);
    expect(player.submissions, cases.length);
    allowed = true;
    expect(saved, isEmpty);
    player.failure = null;
    player.publish(
      PhaseChanged(before.information!.generation, PlaybackPhase.buffering),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.selectTrack(tracks.last).code, 'TRACK-103');
    player.publish(
      PhaseChanged(before.information!.generation, PlaybackPhase.paused),
    );
    await Future<void>.delayed(Duration.zero);
    // Selecting the actual default is confirmed without a new event.
    expect(session.selectTrack(tracks.first), TrackResult.accepted);
    expect(saved.single.audio, isNotNull);
    // An accepted command without a driver confirmation is not a success.
    expect(session.selectTrack(tracks.last), TrackResult.accepted);
    // Stop immediately, before the next observation. Even a queued
    // confirmation must never overwrite the last successful choice.
    player.publish(
      TracksChanged(
        before.information!.generation,
        (
          seek: true,
          hardwareDecoding: false,
          audio: const [1, 2],
          subtitles: const [],
        ),
        2,
        null,
      ),
    );
    session.stop();
    await Future<void>.delayed(Duration.zero);
    expect(session.selectTrack(tracks.last).code, 'TRACK-101');
    expect(player.submissions, cases.length + 2);
    expect(saved, hasLength(1));
  });
}
