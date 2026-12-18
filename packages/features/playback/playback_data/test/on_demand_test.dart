import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

/// Check synthetic routing at the engine boundary without retaining a URL.
final class _Probe extends SessionPlayer {
  int opens = 0;
  bool matched = false;
  @override
  void load(Tune tune, MediaSource source) {
    opens++;
    final path = source.uri.pathSegments;
    matched =
        tune.kind == MediaKind.onDemand &&
        source.format == StreamFormat.mkv &&
        path.length == 4 &&
        path.first == 'series' &&
        path.last == '102.mkv' &&
        source.permitsHandoff?.call(Uri.https('media.invalid', '/opaque')) ==
            true &&
        source.permitsHandoff?.call(
              Uri.https('media.invalid', '/SYNTHETIC-USER'),
            ) ==
            false;
    publish(PhaseChanged(tune.generation, PlaybackPhase.playing));
  }

  @override
  void release() {}
  @override
  void setPaused(bool value) {}
  @override
  void setPosition(Duration value) {}
  @override
  void setTrack(TrackKind kind, int? id) {}
}

void main() {
  test('episode identity survives duplicate titles and missing numbers, and fails closed on replacement', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials(
        'https://example.invalid',
        'synthetic-user',
        'synthetic-password',
      ),
    );
    db.beginSection(LibraryKind.series)
      ..stage([
        GroupRow('a', 'Series'),
        ListingRow('show_A', 'Show', groups: ['a']),
      ])
      ..commit();
    final first = EpisodeRow('101', 'Same', season: 0, format: 'mp4');
    final second = EpisodeRow('102', 'Same', season: 0, format: 'mkv');
    db.cacheEpisodes('show_A', 'Show', [first, second]);
    final driver = _Probe();
    addTearDown(driver.dispose);
    final session = XtreamOnDemandSession(driver, db, vault, OriginPolicy());
    addTearDown(session.stop);
    const target = OnDemandTarget(
      'show_A',
      'Show',
      format: 'mkv',
      episode: (id: '102', title: 'Same', season: 0, number: null),
    );
    expect(
      (await session
              .play(target, () => true)
              .firstWhere((event) => event.phase != OnDemandPhase.loading))
          .phase,
      OnDemandPhase.playing,
    );
    expect(driver.matched, isTrue);
    session.stop();
    db.cacheEpisodes('show_A', 'Show', [first]);
    expect(
      (await session.play(target, () => true).single).phase,
      OnDemandPhase.denied,
    );
    db.cacheEpisodes('show_A', 'Show', [second]);
    final pending = session.play(target, () => true).last;
    db.setProtected(LibraryKey(LibraryKind.series, 'a'), enabled: true);
    expect((await pending).phase, OnDemandPhase.denied);
    expect(driver.opens, 1);
  });
  test('episode changes invalidate choices while pause, position and picture updates preserve them', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
    );
    db.beginSection(LibraryKind.series)
      ..stage([
        GroupRow('a', 'Local'),
        ListingRow('show', 'Series', groups: ['a']),
      ])
      ..commit();
    db.cacheEpisodes('show', 'Series', [
      for (final id in ['1', '2'])
        EpisodeRow(id, 'Episode', season: 1, format: 'mp4'),
    ]);
    final player = ScriptedPlayer();
    addTearDown(player.dispose);
    final session = XtreamOnDemandSession(player, db, vault, OriginPolicy());
    addTearDown(session.stop);
    final progress = <OnDemandProgress>[];
    var allowed = true;
    Future<void> open(String id) async {
      final item = OnDemandTarget(
        'show',
        'Series',
        format: 'mp4',
        episode: (id: id, title: 'Episode', season: 1, number: null),
      );
      final subscription = session
          .play(item, () => allowed)
          .listen(progress.add);
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      expect(progress.last.phase, OnDemandPhase.playing);
    }

    List<PlaybackTrack> tracks() => progress.last.information!.tracks!;
    await open('1');
    final audio = tracks()[1];
    session.pause(true);
    const position = Duration(seconds: 12);
    session.seek(position);
    player.video((
      width: 1280,
      height: 720,
      fps: 25,
      codec: VideoEncoding.h264,
    ));
    await Future<void>.delayed(Duration.zero);
    expect(tracks()[1], same(audio));
    expect(session.selectTrack(audio), TrackResult.accepted);
    await Future<void>.delayed(Duration.zero);
    expect(tracks()[1].selected, isTrue);
    expect(session.selectTrack(tracks().last), TrackResult.accepted);
    await Future<void>.delayed(Duration.zero);
    expect(tracks().last.selected, isTrue);
    expect(session.selectTrack(tracks()[2]), TrackResult.accepted);
    await Future<void>.delayed(Duration.zero);
    expect(tracks()[2].selected, isTrue);
    expect(tracks()[1].selected, isTrue);
    expect(progress.last.phase, OnDemandPhase.paused);
    expect(progress.last.position, position);
    expect(player.commands, ['open']);
    final stale = tracks().last;
    await open('2');
    expect(session.selectTrack(stale), TrackResult.stale);
    expect(tracks().first.selected, isTrue);
    expect(tracks().last.selected, isFalse);
    allowed = false;
    expect(session.selectTrack(tracks().last), TrackResult.denied);
    expect(player.commands, ['open', 'stop', 'open']);
  });

  for (final format in ['mp4', 'mkv']) {
    test(
      'movie session plays $format, rejects access changes and stops on relock',
      () async {
        final db = MemoryDatabase();
        addTearDown(db.close);
        final vault = FakeVaultStore().open(VaultAccount.generate());
        addTearDown(vault.close);
        await vault.replace(
          ProviderCredentials(
            'https://example.invalid',
            'synthetic-user',
            'synthetic-password',
          ),
        );
        db.beginSection(LibraryKind.movies)
          ..stage([
            GroupRow('a', 'Films'),
            ListingRow('42', 'Same', groups: ['a'], format: format),
          ])
          ..commit();
        final driver = ScriptedPlayer();
        addTearDown(driver.dispose);
        final session = XtreamOnDemandSession(
          driver,
          db,
          vault,
          OriginPolicy(),
        );
        addTearDown(session.stop);
        final item = OnDemandTarget('42', 'Same', format: format);
        expect(
          (await session.play(item, () => false).single).phase,
          OnDemandPhase.denied,
        );
        expect(driver.commands, isEmpty);
        final playing = Completer<void>();
        final events = session.play(item, () => true).map((event) {
          if (event.phase == OnDemandPhase.playing && !playing.isCompleted)
            playing.complete();
          return event;
        }).toList();
        await playing.future;
        driver.video((
          codec: VideoEncoding.hevc,
          width: 1920,
          height: 1080,
          fps: 60000 / 1001,
        ));
        session.pause(true);
        session.seek(const Duration(seconds: 4));
        await Future<void>.delayed(Duration.zero);
        db.setProtected(LibraryKey(LibraryKind.movies, 'a'), enabled: true);
        final result = await events;
        expect(result.last.phase, OnDemandPhase.denied);
        expect(result.last.information, isNull);
        final selected = result
            .where((event) => event.phase == OnDemandPhase.paused)
            .last
            .information!;
        expect(selected.identity, 'Same');
        expect(selected.format, 'HEVC · 1920 × 1080 · 59.94 fps');
        expect(
          result
              .firstWhere((event) => event.phase == OnDemandPhase.playing)
              .information!
              .format,
          'H.264 · 1280 × 720 · 59.94 fps',
        );
        expect(
          result.where(
            (event) =>
                event.phase == OnDemandPhase.paused &&
                event.position.inSeconds == 4,
          ),
          isNotEmpty,
        );
        expect(driver.commands, ['open', 'stop']);
        expect(
          (await session.play(item, () => true).single).phase,
          OnDemandPhase.denied,
        );
        expect(driver.commands, ['open', 'stop']);
      },
    );
  }
}
