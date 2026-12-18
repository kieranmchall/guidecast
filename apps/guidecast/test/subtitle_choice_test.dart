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
  Future<void> verify({required bool download}) async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Orbit', format: 'mp4')])
      ..commit();
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
    );
    final directory = _Directory();
    final player = ScriptedPlayer();
    addTearDown(player.dispose);
    final session = XtreamOnDemandSession(player, db, vault, OriginPolicy());
    final watch = WatchOnDemand(
      session,
      subtitles: directory,
      receiveSubtitle: download
          ? null
          : session.preparedSubtitles(directory.read),
      downloadSubtitle: download
          ? session.downloadedSubtitles(directory.fetch)
          : null,
    );
    addTearDown(watch.stop);
    final events = <OnDemandProgress>[];
    var allowed = true;
    const item = OnDemandTarget('1', 'Orbit', format: 'mp4');
    final sub = watch.start(item, () => allowed).listen(events.add);
    addTearDown(sub.cancel);
    Future<void> flush() => Future<void>.delayed(Duration.zero);
    await flush();
    const position = Duration(seconds: 4);
    player.advance(position);
    await flush();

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
    final revoked = await prepare(0);
    allowed = false;
    await expectLater(
      revoked(),
      throwsA(SubtitleSearchProblem.selectionDenied),
    );
    expect(directory.reads, [1, 2, 3, 0, 1]);
    expect(events.last.phase, OnDemandPhase.playing);
    expect(events.last.position, position);
    expect(player.commands, ['open']);
    expect(player.seeks, isEmpty);
  }

  test(
    'prepared choices reach the exact active movie and preserve playback on failure',
    () => verify(download: false),
  );
  test(
    'download only the selected result, retry, switch and turn off on one tune',
    () => verify(download: true),
  );
}
