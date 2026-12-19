import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

/// Two indistinguishable results, a malformed file and a missing file.
final class _Directory implements SubtitleDirectory {
  late List<SubtitleFile> files;
  final reads = <int>[];

  @override
  Future<List<SubtitleFile>> search(
    SubtitleMetadata query, {
    required Future<void> cancelled,
  }) async => files = List.generate(4, (_) => SubtitleFile(query));

  Stream<List<int>> fetch(
    SubtitleFile file, {
    required Future<void> cancelled,
  }) async* {
    final bytes = read(file);
    if (bytes == null) throw SubtitleFetchFailure.missing;
    if (bytes.isEmpty) return;
    yield bytes.sublist(0, 4);
    yield bytes.sublist(4);
  }

  Uint8List? read(SubtitleFile file) {
    final index = files.indexOf(file);
    reads.add(index);
    if (index == 3) return null;
    if (index == 2) return Uint8List(0);
    return Uint8List.fromList(
      utf8.encode('1\n00:00:01,000 --> 00:00:09,000\nCaption $index\n'),
    );
  }
}

void main() {
  Future<void> verify(
    String format, {
    required bool download,
    bool inFlight = false,
  }) async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Orbit', format: format)])
      ..commit();
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
    );
    final directory = _Directory();
    final video = 'a' * 64;
    var identified = 0;
    final player = inFlight
        ? ScriptedPlayer(
            videoFingerprint: video,
            fileDigest: (_) {
              identified++;
              return 'b' * 64;
            },
          )
        : ScriptedPlayer();
    addTearDown(player.dispose);
    final session = XtreamOnDemandSession(
      player,
      db,
      vault,
      OriginPolicy(),
      resolveSubtitle: inFlight ? (_) => null : null,
    );
    late StreamController<List<int>> chunks;
    final watch = WatchOnDemand(
      session,
      subtitles: directory,
      receiveSubtitle: download
          ? null
          : session.preparedSubtitles(directory.read),
      downloadSubtitle: download
          ? session.downloadedSubtitles(
              inFlight
                  ? (file, {required cancelled}) => chunks.stream
                  : directory.fetch,
            )
          : null,
    );
    addTearDown(watch.stop);
    final events = <OnDemandProgress>[];
    var allowed = true;
    final item = OnDemandTarget('1', 'Orbit', format: format);
    final sub = watch.start(item, () => allowed).listen(events.add);
    addTearDown(sub.cancel);
    Future<void> flush() => Future<void>.delayed(Duration.zero);
    await flush();
    const position = Duration(seconds: 4);
    player.advance(position);
    await flush();

    void stillPlaying() {
      expect(events.last.phase, OnDemandPhase.playing);
      expect(events.last.position, position);
      expect(player.commands, ['open']);
      expect(player.seeks, isEmpty);
    }

    void denied() {
      expect(events.last.phase, OnDemandPhase.denied);
      expect(events.last.information, isNull);
      expect(
        events.where((e) => e.phase == OnDemandPhase.denied),
        hasLength(1),
      );
      expect(player.commands, ['open', 'stop']);
      expect(player.seeks, isEmpty);
    }

    if (inFlight) {
      final key = (item: ProgressKey.movie('1'), fingerprint: video);
      for (final cancel in [true, false]) {
        chunks = StreamController<List<int>>();
        final lookup = watch.openSubtitleSearch(events.last.information!)!;
        final offers = await lookup.search(title: 'Orbit', language: 'en');
        final result = lookup.chooseAsync(offers!.first);
        final bytes = directory.read(directory.files.first)!;
        chunks.add(bytes.sublist(0, 4));
        await flush();
        expect(chunks.hasListener, isTrue);
        stillPlaying();
        if (cancel) {
          lookup.cancel();
        } else {
          // No host stop or database event. The second chunk observes denial.
          allowed = false;
        }
        chunks.add(bytes.sublist(4));
        expect(await result, isFalse);
        await chunks.close();
        await flush();
        expect(identified, 0);
        expect(db.subtitleChoices.read(key)?.selected, isFalse);
        if (cancel) {
          stillPlaying();
        } else {
          denied();
        }
      }
      return;
    }

    List<PlaybackTrack> tracks() => events.last.information!.tracks!
        .where((track) => track.subtitle)
        .toList();
    int selected() => tracks().indexWhere((track) => track.selected);
    Future<Future<void> Function()> prepare(int index) async {
      final lookup = watch.openSubtitleSearch(events.last.information!)!;
      final offers = await lookup.search(
        title: 'Orbit',
        language: 'en',
        year: '2024',
      );
      expect(offers, hasLength(4));
      return () async {
        if (download) {
          expect(await lookup.chooseAsync(offers![index]), isTrue);
        } else {
          lookup.choose(offers![index]);
        }
      };
    }

    final second = await prepare(1);
    expect(directory.reads, isEmpty);
    await second();
    await flush();
    expect(selected(), 2);
    final previous = tracks().last;
    await expectLater(
      (await prepare(2))(),
      throwsA(
        download
            ? SubtitleSearchProblem.downloadEmpty
            : SubtitleSearchProblem.fileEmpty,
      ),
    );
    await expectLater(
      (await prepare(3))(),
      throwsA(
        download
            ? SubtitleSearchProblem.downloadMissing
            : SubtitleSearchProblem.fileMissing,
      ),
    );
    await flush();
    expect(tracks().last, same(previous));
    expect(previous.selected, isTrue);
    await (await prepare(0))();
    await flush();
    expect(selected(), 3);
    expect(watch.selectTrack(previous), TrackResult.stale);
    expect(watch.selectTrack(tracks().first), TrackResult.accepted);
    await flush();
    expect(selected(), 0);
    await (await prepare(1))();
    await flush();
    expect(selected(), 2);
    expect(tracks(), hasLength(4));
    stillPlaying();
    final revoked = await prepare(0);
    allowed = false;
    await expectLater(
      revoked(),
      throwsA(SubtitleSearchProblem.selectionDenied),
    );
    expect(directory.reads, [1, 2, 3, 0, 1]);
    await flush();
    denied();
  }

  for (final format in ['mp4', 'mkv']) {
    test(
      '$format prepared choices preserve the movie on failure and stop on revocation',
      () => verify(format, download: false),
    );
    test(
      '$format selected downloads preserve the tune until access is revoked',
      () => verify(format, download: true),
    );
    test(
      '$format cancellation keeps playback but revocation between chunks stops it once',
      () => verify(format, download: true, inFlight: true),
    );
  }
}
