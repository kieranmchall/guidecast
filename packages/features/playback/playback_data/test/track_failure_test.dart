import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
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

void main() {
  test('explicit Off overrides a default caption but a refusal keeps the actual selection', () async {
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
    final player = _RejectingPlayer()
      ..captions = true
      ..failure = PlayerFailure.unsupported;
    addTearDown(player.dispose);
    final session = XtreamOnDemandSession(
      player,
      db,
      vault,
      OriginPolicy(),
      beginHistory: (_) => (
        resume: const Duration(seconds: 23),
        tracks: (audio: null, subtitle: 'off'),
        rememberTracks: (_) =>
            fail('A fallback must not replace the saved choice'),
        observe: (_, _) {},
        flush: () {},
        finish: (_) {},
      ),
    );
    addTearDown(session.stop);
    final paused = await session
        .play(const OnDemandTarget('1', 'Movie', format: 'mp4'), () => true)
        .firstWhere((event) => event.phase == OnDemandPhase.paused);
    expect(player.commands, [(TrackKind.subtitle, null)]);
    final tracks = paused.information!.tracks!;
    expect(tracks.last.selected, isTrue);
    expect(
      tracks.singleWhere((choice) => choice.label == 'Subtitles off').selected,
      isFalse,
    );
  });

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
    // Selecting the actual default is confirmed without a new event.
    expect(session.selectTrack(tracks.first), TrackResult.accepted);
    expect(saved.single.audio, isNotNull);
    // An accepted command without a driver confirmation is not a success.
    expect(session.selectTrack(tracks.last), TrackResult.accepted);
    player.publish(
      PhaseChanged(before.information!.generation, PlaybackPhase.buffering),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.selectTrack(tracks.last).code, 'TRACK-103');
    session.stop();
    expect(session.selectTrack(tracks.last).code, 'TRACK-101');
    expect(player.submissions, cases.length + 2);
    expect(saved, hasLength(1));
  });
}
