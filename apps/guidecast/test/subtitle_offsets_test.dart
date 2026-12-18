import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

/// An observed selection starts at zero every time, so the only way to
/// recover its correction is through the actual file-backed repository.
final class _Player extends SessionPlayer implements SubtitleTiming {
  late Tune tune;
  late TracksChanged snapshot;
  var offset = Duration.zero;
  int opens = 0;
  String? version = 'a';
  bool reversed = false;

  @override
  void load(Tune tune, MediaSource source) {
    this.tune = tune;
    opens++;
    setTrack(TrackKind.subtitle, 1);
    publish(PhaseChanged(tune.generation, PlaybackPhase.playing));
  }

  @override
  void setTrack(TrackKind kind, int? id) {
    expect(kind, TrackKind.subtitle);
    offset = Duration.zero;
    final file = version;
    final ordinal = id != null && reversed ? 3 - id : id;
    snapshot = TracksChanged(
      tune.generation,
      (
        seek: true,
        hardwareDecoding: false,
        audio: const [1],
        subtitles: const [1, 2],
      ),
      1,
      id,
      subtitleLanguages: const {
        1: TrackLanguage.english,
        2: TrackLanguage.english,
      },
      subtitleFingerprint: file == null || ordinal == null
          ? null
          : '$file$ordinal' * 32,
    );
    publish(snapshot);
  }

  @override
  Duration subtitleOffset({required TracksChanged expected}) {
    expect(expected, same(snapshot));
    return offset;
  }

  @override
  void setSubtitleOffset(Duration value, {required TracksChanged expected}) {
    expect(expected, same(snapshot));
    offset = value;
  }

  @override
  void release() {}
  @override
  void setPosition(Duration position) => fail('Unexpected seek');
  @override
  void setPaused(bool value) => fail('Unexpected pause');
}

void main() {
  test('exact per-track offsets survive a restart, replay, refresh, reset and track switches', () async {
    final dir = Directory.systemTemp.createTempSync('guidecast_caption_test_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/items.sqlite';
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
    );
    late LocalDatabase db;
    late _Player player;
    late WatchOnDemand watch;
    final events = <OnDemandProgress>[];
    StreamSubscription<OnDemandProgress>? subscription;

    void publish() {
      for (final kind in [LibraryKind.movies, LibraryKind.series]) {
        db.beginSection(kind)
          ..stage([
            ListingRow(
              '1',
              'Shared title',
              format: kind == LibraryKind.movies ? 'mp4' : null,
            ),
            ListingRow(
              '2',
              'Shared title',
              format: kind == LibraryKind.movies ? 'mp4' : null,
            ),
          ])
          ..commit();
      }
      db.cacheEpisodes('1', 'Shared title', [
        for (final id in ['1', '2'])
          EpisodeRow(
            id,
            'Part',
            season: 1,
            number: int.parse(id),
            format: 'mp4',
          ),
      ]);
    }

    void open() {
      db = openLocalDatabase(path);
      player = _Player();
      watch = WatchOnDemand(
        XtreamOnDemandSession(player, db, vault, OriginPolicy()),
      );
    }

    Future<void> close() async {
      await subscription?.cancel();
      watch.stop();
      player.dispose();
      db.close();
    }

    open();
    addTearDown(close);
    publish();

    Future<void> play(OnDemandTarget item) async {
      await subscription?.cancel();
      events.clear();
      subscription = watch.start(item, () => true).listen(events.add);
      await Future<void>.delayed(Duration.zero);
      expect(events.last.phase, OnDemandPhase.playing);
    }

    List<PlaybackTrack> tracks() =>
        events.last.information!.tracks!.where((t) => t.subtitle).toList();
    Future<void> choose(int track) async {
      final opens = player.opens;
      expect(watch.selectTrack(tracks()[track]), TrackResult.accepted);
      await Future<void>.delayed(Duration.zero);
      expect(player.opens, opens);
    }

    void adjust(TimingAction action, int ms) {
      final track = tracks().singleWhere((track) => track.canTime);
      final result = watch.timing(track, action);
      expect(result.problem, isNull);
      expect(result.offset, Duration(milliseconds: ms));
      expect(player.offset, result.offset);
    }

    const movie = OnDemandTarget('1', 'Shared title', format: 'mp4');
    OnDemandTarget episode(int n) => OnDemandTarget(
      '1',
      'Shared title',
      format: 'mp4',
      episode: (id: '$n', title: 'Part', season: 1, number: n),
    );
    await play(movie);
    adjust(TimingAction.earlier, -100);
    final stale = tracks()[1];
    await choose(2);
    expect(
      watch.timing(stale, TimingAction.reset).problem,
      TimingProblem.stale,
    );
    adjust(TimingAction.read, 0);
    adjust(TimingAction.later, 100);
    await choose(0);
    await choose(1);
    expect(player.offset.inMilliseconds, -100);
    expect(player.opens, 1);
    await play(episode(1));
    adjust(TimingAction.read, 0);
    adjust(TimingAction.later, 100);
    adjust(TimingAction.later, 200);
    await play(episode(2));
    adjust(TimingAction.read, 0);
    await close();

    open();
    // Prepared files can arrive in reverse order in a fresh player. Only
    // content fingerprints determine the correction, never the new ordinal.
    player.reversed = true;
    await play(movie);
    adjust(TimingAction.read, 100);
    await choose(2);
    adjust(TimingAction.read, -100);
    player.reversed = false;
    await play(movie.fromStart());
    expect(player.offset.inMilliseconds, -100);
    await choose(2);
    expect(player.offset.inMilliseconds, 100);
    publish();
    await play(episode(1));
    expect(player.offset.inMilliseconds, 200);
    adjust(TimingAction.reset, 0);
    await play(const OnDemandTarget('2', 'Shared title', format: 'mp4'));
    adjust(TimingAction.read, 0);
    player.version = 'b';
    await play(movie);
    adjust(TimingAction.read, 0);
    adjust(TimingAction.later, 100);
    player.version = null;
    await play(movie);
    adjust(TimingAction.read, 0);
    adjust(TimingAction.earlier, -100);
    await play(movie);
    adjust(TimingAction.read, 0);
    await close();

    open();
    await play(episode(1));
    adjust(TimingAction.read, 0);
    await play(movie);
    expect(player.offset.inMilliseconds, -100);
    await choose(2);
    expect(player.offset.inMilliseconds, 100);
    player.version = 'b';
    await play(movie);
    expect(player.offset.inMilliseconds, 100);
    watch.stop();
    db.reset();
    publish();
    await play(movie);
    adjust(TimingAction.read, 0);
  });
}
