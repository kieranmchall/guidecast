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
  late Object failure;
  int submissions = 0;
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
          subtitles: const [],
        ),
        1,
        null,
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
  void setPosition(Duration position) => throw StateError('Unexpected seek');
  @override
  void setTrack(TrackKind kind, int? id) {
    submissions++;
    throw failure;
  }
}

void main() {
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
    final session = XtreamOnDemandSession(player, db, vault, OriginPolicy());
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
      PlayerFailure.focusDenied: 'TRACK-130',
      PlayerFailure.focusService: 'TRACK-131',
      PlayerFailure.focusNative: 'TRACK-132',
      PlayerFailure.focusChannel: 'TRACK-133',
      PlayerFailure.focusReply: 'TRACK-134',
      PlayerFailure.focusTimeout: 'TRACK-135',
      PlayerFailure.focusCleanupPending: 'TRACK-136',
      PlayerFailure.focusCleanupFailed: 'TRACK-137',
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
    player.publish(
      PhaseChanged(before.information!.generation, PlaybackPhase.buffering),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.selectTrack(tracks.last).code, 'TRACK-103');
    session.stop();
    expect(session.selectTrack(tracks.last).code, 'TRACK-101');
    expect(player.submissions, cases.length);
  });
}
