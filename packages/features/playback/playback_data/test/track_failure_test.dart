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
