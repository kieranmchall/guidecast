import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/audio_focus.dart';
import 'package:player_core/player_core.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

enum _Cleanup implements PlaybackCleanup {
  empty(),
  player(playerFailed: true),
  focus(focusFailed: true),
  texture(textureFailed: true),
  playerFocus(playerFailed: true, focusFailed: true),
  playerTexture(playerFailed: true, textureFailed: true),
  textureFocus(textureFailed: true, focusFailed: true),
  all(playerFailed: true, textureFailed: true, focusFailed: true);

  const _Cleanup({
    this.playerFailed = false,
    this.textureFailed = false,
    this.focusFailed = false,
  });
  @override
  final bool playerFailed;
  @override
  final bool textureFailed;
  @override
  final bool focusFailed;
}

base class _Blocked extends SessionPlayer {
  @override
  void load(Tune tune, MediaSource source) =>
      this.fail(tune, PlayerFailure.focusCleanupFailed);

  @override
  void release() {}
  @override
  void setPaused(bool paused) {}
  @override
  void setPosition(Duration position) {}
  @override
  void setTrack(TrackKind kind, int? id) {}
}

final class _Detailed extends _Blocked implements BlockedCleanupSource {
  _Cleanup? detail;
  Tune? attempted;
  final lookups = <Tune>[];
  bool beforeResolution = false;

  @override
  Future<int> open(MediaKind kind, ResolveSource resolve) => beforeResolution
      ? Future.error(PlayerFailure.focusCleanupFailed)
      : super.open(kind, resolve);

  @override
  void load(Tune tune, MediaSource source) {
    attempted = tune;
    super.load(tune, source);
  }

  @override
  PlaybackCleanup? blockedCleanup(Tune tune) {
    lookups.add(tune);
    return identical(attempted, tune) ? detail : null;
  }
}

void main() {
  late MemoryDatabase db;
  late CredentialVault vault;
  setUp(() async {
    db = MemoryDatabase();
    addTearDown(db.close);
    for (final kind in [LibraryKind.live, LibraryKind.movies]) {
      db.beginSection(kind)
        ..stage([ListingRow('1', 'Synthetic', format: 'mp4')])
        ..commit();
    }
    vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
    );
  });

  for (final legacy in [false, true]) {
    test(
      legacy
          ? 'legacy engine keeps the generic cleanup failure'
          : 'live and movie cleanup failures use only the tune being opened',
      () async {
        final player = legacy ? _Blocked() : _Detailed();
        addTearDown(player.dispose);
        final live = XtreamLive(player, vault, OriginPolicy(), db);
        addTearDown(live.stop);
        final movie = XtreamOnDemandSession(player, db, vault, OriginPolicy());
        addTearDown(movie.stop);

        void checkLookup(MediaKind kind) {
          if (player is! _Detailed) return;
          if (player.beforeResolution) {
            expect(player.lookups, isEmpty);
          } else {
            expect(player.attempted?.kind, kind);
            expect(player.lookups, isNotEmpty);
            expect(player.lookups, everyElement(same(player.attempted)));
            player.lookups.clear();
          }
        }

        Future<void> check(
          AudioFocusProblem problem,
          OnDemandPhase phase,
        ) async {
          expect(
            await live.start(LiveChannel('1'), LiveFormat.hls).first,
            LiveEvent.failed,
          );
          expect(live.audioFocusProblem, problem);
          expect(live.videoProblem, isNull);
          expect(problem.restartRequired, isTrue);
          checkLookup(MediaKind.live);
          live.stop();

          const film = OnDemandTarget('1', 'Synthetic', format: 'mp4');
          final result = await movie.play(film, () => true).last;
          expect(result.phase, phase);
          expect(result.phase.audioFocusProblem, problem);
          checkLookup(MediaKind.onDemand);
        }

        if (player is _Detailed) {
          for (final (detail, problem, phase) in [
            (
              _Cleanup.player,
              AudioFocusProblem.playerRelease,
              OnDemandPhase.playerRelease,
            ),
            (
              _Cleanup.focus,
              AudioFocusProblem.focusRelease,
              OnDemandPhase.focusRelease,
            ),
            (
              _Cleanup.texture,
              AudioFocusProblem.textureRelease,
              OnDemandPhase.textureRelease,
            ),
            (
              _Cleanup.playerFocus,
              AudioFocusProblem.playerFocusRelease,
              OnDemandPhase.playerFocusRelease,
            ),
            (
              _Cleanup.playerTexture,
              AudioFocusProblem.playerTextureRelease,
              OnDemandPhase.playerTextureRelease,
            ),
            (
              _Cleanup.textureFocus,
              AudioFocusProblem.textureFocusRelease,
              OnDemandPhase.textureFocusRelease,
            ),
            (
              _Cleanup.all,
              AudioFocusProblem.allRelease,
              OnDemandPhase.allRelease,
            ),
            (
              _Cleanup.empty,
              AudioFocusProblem.cleanupFailed,
              OnDemandPhase.focusCleanupFailed,
            ),
            (
              null,
              AudioFocusProblem.cleanupFailed,
              OnDemandPhase.focusCleanupFailed,
            ),
          ]) {
            player.detail = detail;
            await check(problem, phase);
          }
          // An early denial has no tune. Never consult the previous attempt.
          player.detail = _Cleanup.texture;
          player.beforeResolution = true;
        }
        await check(
          AudioFocusProblem.cleanupFailed,
          OnDemandPhase.focusCleanupFailed,
        );
      },
    );
  }
}
