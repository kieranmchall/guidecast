import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:account_data/account_data.dart';
import 'package:account_domain/account_domain.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:protection_application/protection_application.dart';
import 'package:protection_data/protection_data.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

enum PlaybackCase {
  liveHls(Shelf.live),
  liveTs(Shelf.live),
  movieHandoff(Shelf.movies),
  episodeHandoff(Shelf.series),
  movie(Shelf.movies),
  episode(Shelf.series),
  movieMp4(Shelf.movies, 'mp4'),
  movieMkv(Shelf.movies, 'mkv'),
  episodeMp4(Shelf.series, 'mp4'),
  episodeMkv(Shelf.series, 'mkv');

  const PlaybackCase(this.shelf, [this.format]);
  bool get requiresHandoff => this == movieHandoff || this == episodeHandoff;
  final Shelf shelf;
  final String? format;
}

enum Outcome {
  passed,
  refused,
  backoff,
  stale,
  routing,
  configuration,
  localLockBusy,
  localLockUnavailable,
  initialActivityMissing,
  initialActivityInvalid,
  initialActivityActive,
  preTuneActivityMissing,
  preTuneActivityInvalid,
  preTuneActivityActive,
  invalidConfiguration,
  initialLoginRejected,
  initialLoginExpired,
  initialLoginUnreachable,
  initialLoginCertificate,
  initialLoginRedirect,
  initialLoginMalformed,
  initialLoginStorage,
  initialLoginAccessDenied,
  initialLoginDifferentAccount,
  initialLoginCancelled,
  preTuneLoginRejected,
  preTuneLoginExpired,
  preTuneLoginUnreachable,
  preTuneLoginCertificate,
  preTuneLoginRedirect,
  preTuneLoginMalformed,
  preTuneLoginStorage,
  preTuneLoginAccessDenied,
  preTuneLoginDifferentAccount,
  preTuneLoginCancelled,
  playerAuthentication,
  videoRegistry,
  videoContext,
  videoTexture,
  videoRenderer,
  videoSurface,
  videoDraw,
  videoOutput,
  catalogueSetup,
  catalogueStorage,
  catalogueUnexpectedEmpty,
  cataloguePublication,
  catalogueCancelled,
  groupsDenied,
  groupsBlocked,
  groupsUnreachable,
  groupsMalformed,
  listingsDenied,
  listingsBlocked,
  listingsUnreachable,
  listingsMalformed,
  episodeMetadataDenied,
  episodeMetadataBlocked,
  episodeMetadataUnreachable,
  episodeMetadataMalformed,
  episodeMetadataUnexpectedEmpty,
  episodeMetadataStorage,
  episodeMetadataCancelled,
  missingMedia,
  blockedRedirect,
  missingHandoff,
  transport,
  unsupported,
  noFrames,
  stalled,
  noAudio,
  seekUnavailable,
  seekCommand,
  missingRange,
  postSeekTimeout,
  cancelled,
  timeout,
  cleanup,
  failed,
}

/// Only fixed player categories may refine a blocked redirect. Keep the
/// generic failure if diagnostics are incomplete or inconsistent.
String redirectResult(
  MediaOperation? operation,
  MediaStage? stage,
  MediaRefusal? reason, {
  required bool? delegatedResponse,
  RedirectDetail? detail,
}) {
  const blocked = 'blockedRedirect';
  if (operation == null) return blocked;
  if (reason == MediaRefusal.localPolicy &&
      (stage == MediaStage.connection || stage == MediaStage.headers)) {
    return '$blocked.${operation.name}.${stage!.name}.localPolicy';
  }
  if (stage != MediaStage.response || delegatedResponse == null) return blocked;
  final source = delegatedResponse ? 'delegated' : 'provider';
  if (detail != null) {
    final suffix = switch ((reason, delegatedResponse, detail)) {
      (MediaRefusal.crossOrigin, false, RedirectDetail.providerHostChange) =>
        'crossOrigin.providerHostChange',
      (MediaRefusal.crossOrigin, false, RedirectDetail.providerPortChange) =>
        'crossOrigin.providerPortChange',
      (MediaRefusal.crossOrigin, false, RedirectDetail.providerSchemeChange) =>
        'crossOrigin.providerSchemeChange',
      (MediaRefusal.crossOrigin, true, RedirectDetail.onwardRedirect) =>
        'crossOrigin.onwardRedirect',
      (MediaRefusal.crossOrigin, _, RedirectDetail.unsafeReference) =>
        'crossOrigin.unsafeReference',
      (MediaRefusal.sameOriginPolicy, _, RedirectDetail.unsafeReference) =>
        'sameOriginPolicy.unsafeReference',
      _ => null,
    };
    return suffix == null
        ? blocked
        : '$blocked.${operation.name}.response.$source.$suffix';
  }
  return switch (reason) {
    MediaRefusal.missingRedirect ||
    MediaRefusal.emptyRedirect ||
    MediaRefusal.invalidRedirect ||
    MediaRefusal.crossOrigin ||
    MediaRefusal.sameOriginPolicy ||
    MediaRefusal.redirectLimit =>
      '$blocked.${operation.name}.response.$source.${reason!.name}',
    _ => blocked,
  };
}

/// Setup, storage and final publication can fail independently of a response.
Outcome catalogueFailure(
  CatalogueStage? stage,
  ImportFailure failure,
) => switch ((stage, failure)) {
  (_, ImportFailure.storage) => Outcome.catalogueStorage,
  (_, ImportFailure.cancelled) => Outcome.catalogueCancelled,
  (_, ImportFailure.unexpectedEmpty) => Outcome.catalogueUnexpectedEmpty,
  (null, _) => Outcome.catalogueSetup,
  (CatalogueStage.publication, _) => Outcome.cataloguePublication,
  (CatalogueStage.groups, ImportFailure.denied) => Outcome.groupsDenied,
  (CatalogueStage.groups, ImportFailure.blocked) => Outcome.groupsBlocked,
  (CatalogueStage.groups, ImportFailure.unreachable) =>
    Outcome.groupsUnreachable,
  (CatalogueStage.groups, ImportFailure.malformed) => Outcome.groupsMalformed,
  (CatalogueStage.listings, ImportFailure.denied) => Outcome.listingsDenied,
  (CatalogueStage.listings, ImportFailure.blocked) => Outcome.listingsBlocked,
  (CatalogueStage.listings, ImportFailure.unreachable) =>
    Outcome.listingsUnreachable,
  (CatalogueStage.listings, ImportFailure.malformed) =>
    Outcome.listingsMalformed,
};

/// Tests and the private executable share the same evidence thresholds.
/// Never accepts a seek discontinuity as elapsed playback.
final class Observation {
  bool frames = false, advanced = false, audio = false;
  Duration? _first, _last;
  int _baseline = 0, _startFrames = 0;
  void reset(int framesBeforeSeek) {
    _baseline = framesBeforeSeek;
    frames = advanced = false;
    _first = _last = null;
  }

  void sample(Duration position, int decoded) {
    frames = decoded - _baseline >= 2;
    if (!frames) return;
    final last = _last;
    if (last == null ||
        position < last ||
        position - last > const Duration(seconds: 1)) {
      _first = position;
      _startFrames = decoded;
    }
    _last = position;
    advanced =
        decoded > _startFrames &&
        position - _first! >= const Duration(seconds: 2);
  }

  Outcome get timeout => result == Outcome.passed ? Outcome.timeout : result;

  Outcome get result => !frames
      ? Outcome.noFrames
      : !advanced
      ? Outcome.stalled
      : !audio
      ? Outcome.noAudio
      : Outcome.passed;
}

enum _SeekStage { initial, waitingForCapability, sent }

/// A seek is issued once, only after the initial playback has been proved.
/// Late capability reports share the original playback deadline.
final class SeekCheck {
  SeekCheck(this.evidence, {required this.requiresHandoff});

  static const _destination = Duration(seconds: 90);
  final Observation evidence;
  final bool requiresHandoff;
  var _stage = _SeekStage.initial;

  bool _validRange(bool? delegated) =>
      delegated != null && (!requiresHandoff || delegated);

  Outcome? sample(
    Duration position,
    int decoded, {
    required bool seekable,
    required bool delegatedOpen,
    required bool? delegatedRange,
    required bool? seekAccepted,
    required void Function(Duration) seek,
  }) {
    if (_stage == _SeekStage.sent) {
      if (seekAccepted == false) return Outcome.seekCommand;
      if (seekAccepted == null) return null;
      if (requiresHandoff && delegatedRange == false) {
        return Outcome.missingRange;
      }
      if (!_validRange(delegatedRange) || position < _destination) return null;
    }
    evidence.sample(position, decoded);
    if (evidence.result != Outcome.passed) return null;
    if (_stage == _SeekStage.sent) return Outcome.passed;
    if (requiresHandoff && !delegatedOpen) return Outcome.missingHandoff;
    if (!seekable) {
      _stage = _SeekStage.waitingForCapability;
      return null;
    }
    evidence.reset(decoded);
    try {
      seek(_destination);
      _stage = _SeekStage.sent;
    } catch (_) {
      return Outcome.seekCommand;
    }
    return null;
  }

  Outcome timeout(bool? delegatedRange, bool? seekAccepted) => switch (_stage) {
    _SeekStage.initial => evidence.timeout,
    _SeekStage.waitingForCapability => Outcome.seekUnavailable,
    _SeekStage.sent when seekAccepted != true => Outcome.seekCommand,
    _SeekStage.sent =>
      _validRange(delegatedRange)
          ? Outcome.postSeekTimeout
          : Outcome.missingRange,
  };
}

/// Only a reviewed build's generated entry point supplies the revision.
Future<void> verifyPlayback(List<String> args, String revision) async {
  exitCode = 1;
  final env = Platform.environment;
  final selected = PlaybackCase.values
      .where((c) => c.name == env['GUIDECAST_PLAYBACK_CASE'])
      .firstOrNull;
  final valid = RegExp(r'^[0-9a-f]{40}$').hasMatch(revision);
  var outcome = Outcome.failed;
  var clean = true;
  final check = _Check();
  RandomAccessFile? lock;
  final signals = <StreamSubscription<ProcessSignal>>[];
  try {
    if (args.isNotEmpty ||
        env.containsKey('CI') ||
        env.containsKey('GITHUB_ACTIONS') ||
        selected == null) {
      throw Outcome.refused;
    }
    if (!valid || revision != env['GUIDECAST_REVIEW_HEAD']) throw Outcome.stale;
    final second = env['GUIDECAST_TEST_SECOND_SERIES'];
    if (second != null &&
        (second != '1' ||
            !const {
              PlaybackCase.episode,
              PlaybackCase.episodeHandoff,
              PlaybackCase.episodeMp4,
              PlaybackCase.episodeMkv,
            }.contains(selected))) {
      throw Outcome.refused;
    }
    // The interactive adapter pins the actual public socket. A managed
    // HTTP proxy cannot provide this guarantee. Fail before authentication,
    // even with a bypass list, rather than routing around the proxy.
    const proxies = {'http_proxy', 'https_proxy', 'all_proxy', 'socks_proxy'};
    if (env.keys.any((k) => proxies.contains(k.toLowerCase()))) {
      throw Outcome.routing;
    }
    String requiredValue(String key) {
      final value = env[key];
      if (value == null || value.trim().isEmpty) throw Outcome.configuration;
      return value;
    }

    final home = requiredValue('HOME');
    final ProviderLogin login;
    try {
      login = Login(
        requiredValue('XTREAM_BASE_URL'),
        requiredValue('XTREAM_USERNAME'),
        requiredValue('XTREAM_PASSWORD'),
      ).validate();
    } on SignInFailure {
      throw Outcome.invalidConfiguration;
    }
    if (HttpClient.findProxyFromEnvironment(login.server) != 'DIRECT') {
      throw Outcome.routing;
    }
    // Exact same process lock as the restricted probe. Never unlink it.
    try {
      lock = File('$home/.guidecast-playback.lock')
          .openSync(mode: FileMode.append);
    } on FileSystemException {
      throw Outcome.localLockUnavailable;
    }
    try {
      lock.lockSync(FileLock.exclusive);
    } on FileSystemException catch (error) {
      // Nonblocking POSIX record locks report EACCES or EAGAIN on conflict.
      // Never expose the OS message or infer contention from other I/O errors.
      final code = error.osError?.errorCode;
      if ((Platform.isLinux && (code == 11 || code == 13)) ||
          (Platform.isMacOS && (code == 35 || code == 13))) {
        throw Outcome.localLockBusy;
      }
      throw Outcome.localLockUnavailable;
    }
    for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
      signals.add(signal.watch().listen((_) => check.abort(Outcome.cancelled)));
    }
    outcome = await check.run(login, selected, secondSeries: second != null);
  } on Outcome catch (reason) {
    outcome = reason;
  } on ImportFailure catch (failure) {
    outcome = catalogueFailure(null, failure);
  } catch (_) {
    outcome = Outcome.failed;
  } finally {
    try {
      await check.close();
    } catch (_) {
      clean = false;
    }
    try {
      lock?.closeSync();
    } catch (_) {
      clean = false;
    }
    for (final signal in signals) {
      await signal.cancel();
    }
    outcome = clean ? check.aborted ?? outcome : Outcome.cleanup;
    final evidence = check.evidence;
    exitCode = switch (outcome) {
      Outcome.passed => 0,
      Outcome.refused || Outcome.stale => 64,
      Outcome.routing ||
      Outcome.localLockBusy ||
      Outcome.localLockUnavailable ||
      Outcome.initialActivityMissing ||
      Outcome.initialActivityInvalid ||
      Outcome.initialActivityActive ||
      Outcome.preTuneActivityMissing ||
      Outcome.preTuneActivityInvalid ||
      Outcome.preTuneActivityActive ||
      Outcome.configuration ||
      Outcome.invalidConfiguration ||
      Outcome.missingMedia => 77,
      _ => 1,
    };
    stdout.writeln(
      jsonEncode({
        'revision': valid ? revision : null,
        'case': selected?.name,
        'decoded': evidence.frames,
        'advanced': evidence.advanced,
        'audio': evidence.audio,
        'cleanup': clean,
        'result': outcome == Outcome.blockedRedirect
            ? redirectResult(
                check.diagnostics.failureOperation,
                check.diagnostics.failureStage,
                check.diagnostics.refusal,
                delegatedResponse: check.diagnostics.delegatedResponse,
                detail: check.diagnostics.redirectDetail,
              )
            : outcome == Outcome.unsupported
            ? check.diagnostics.unsupportedResult ?? outcome.name
            : outcome.name,
      }),
    );
  }
}

final class _Check {
  final db = MemoryDatabase();
  final vault = FakeVaultStore().open(VaultAccount.generate());
  final evidence = Observation();
  final diagnostics = MpvDiagnostics();
  final _done = Completer<Outcome>();
  final _stopped = Completer<void>();
  final _subscriptions = <StreamSubscription<Object?>>[];
  late final account = XtreamAccounts(vault, connect, now: DateTime.now);
  late final protection = ManageProtection(
    SecureProtection(db, vault),
    stop: () => _player?.stop(),
  );
  NetworkClient? _network;
  XtreamCatalogue? _catalogue;
  XtreamTitles? _titles;
  PlayerEngine? _player;
  void Function()? _stop;
  Outcome? aborted;
  Timer? _deadline;

  NetworkClient connect(OriginPolicy policy) => createNetworkClient(
    policy,
    limits: NetworkLimits(maxRetries: 0, maxRedirects: 0),
  );

  void _complete(Outcome value) {
    if (!_done.isCompleted) _done.complete(value);
  }

  void abort(Outcome reason) {
    aborted ??= reason;
    _complete(reason);
    account.cancel();
    _catalogue?.cancel();
    _titles?.dispose();
    _titles = null;
    _player?.stop();
    _network?.close();
  }

  void _active() {
    if (aborted case final reason?) throw reason;
  }

  Future<OriginPolicy> _idle(
    ProviderLogin login, {
    required bool preTune,
  }) async {
    _active();
    try {
      await account.authenticate(login, approvedOrigin: login.insecureOrigin);
      _active();
      if (!account.reportedConnections) {
        throw preTune
            ? Outcome.preTuneActivityMissing
            : Outcome.initialActivityMissing;
      }
      switch (account.connectionInUse) {
        case null:
          throw preTune
              ? Outcome.preTuneActivityInvalid
              : Outcome.initialActivityInvalid;
        case true:
          throw preTune
              ? Outcome.preTuneActivityActive
              : Outcome.initialActivityActive;
        case false:
          break;
      }
      return account.activePolicy;
    } on SignInFailure catch (failure) {
      // Only fixed stage and reason combinations may leave the verifier.
      final (initial, repeat) = switch (failure) {
        SignInFailure.address ||
        SignInFailure.fields => throw Outcome.invalidConfiguration,
        SignInFailure.rejected => (
          Outcome.initialLoginRejected,
          Outcome.preTuneLoginRejected,
        ),
        SignInFailure.expired => (
          Outcome.initialLoginExpired,
          Outcome.preTuneLoginExpired,
        ),
        SignInFailure.unreachable => (
          Outcome.initialLoginUnreachable,
          Outcome.preTuneLoginUnreachable,
        ),
        SignInFailure.certificate => (
          Outcome.initialLoginCertificate,
          Outcome.preTuneLoginCertificate,
        ),
        SignInFailure.redirect => (
          Outcome.initialLoginRedirect,
          Outcome.preTuneLoginRedirect,
        ),
        SignInFailure.malformed => (
          Outcome.initialLoginMalformed,
          Outcome.preTuneLoginMalformed,
        ),
        SignInFailure.storage => (
          Outcome.initialLoginStorage,
          Outcome.preTuneLoginStorage,
        ),
        SignInFailure.accessDenied => (
          Outcome.initialLoginAccessDenied,
          Outcome.preTuneLoginAccessDenied,
        ),
        SignInFailure.differentAccount => (
          Outcome.initialLoginDifferentAccount,
          Outcome.preTuneLoginDifferentAccount,
        ),
        SignInFailure.cancelled => (
          Outcome.initialLoginCancelled,
          Outcome.preTuneLoginCancelled,
        ),
      };
      throw preTune ? repeat : initial;
    }
  }

  bool allowed(Listing item) {
    GroupId key(String id) =>
        (family: Family.values.byName(item.id.shelf.name), id: id);
    return aborted == null &&
        protection.mayOpen(key(item.id.providerId), item.groups.map(key));
  }

  Future<(Listing, OnDemandTarget?)> select(
    PlaybackCase which,
    XtreamCatalogue catalogue,
    XtreamTitles titles, {
    required bool secondSeries,
  }) async {
    final shelf = which.shelf;
    CatalogueStage? stage;
    try {
      await catalogue
          .importSection(shelf, onStage: (value) => stage = value)
          .drain<void>();
    } on ImportFailure catch (failure) {
      throw catalogueFailure(stage, failure);
    }
    _active();
    // Bounded browsing. Never probe a second media item or fall back
    // after a rejected metadata request.
    var details = 0;
    var skipFirst = secondSeries;
    for (var offset = 0; ; offset += 50) {
      final page = catalogue.read(shelf, offset, 50);
      for (final item in page.items) {
        if (!allowed(item)) continue;
        if (shelf == Shelf.live) return (item, null);
        if (!titles.visible(item)) continue;
        bool suitable(OnDemandTarget t) =>
            t.supported &&
            (which.format == null ||
                t.format?.trim().toLowerCase() == which.format);
        if (shelf == Shelf.movies) {
          final target = OnDemandTarget(
            item.id.providerId,
            item.title,
            format: item.format,
          );
          if (suitable(target)) return (item, target);
        } else {
          // The opt-in selects one accessible series before any details read.
          if (skipFirst) {
            skipFirst = false;
            continue;
          }
          if (++details > 5) throw Outcome.missingMedia;
          final TitleDetails rows;
          try {
            rows = await titles.refresh(item);
          } on ImportFailure catch (failure) {
            throw switch (failure) {
              ImportFailure.denied => Outcome.episodeMetadataDenied,
              ImportFailure.blocked => Outcome.episodeMetadataBlocked,
              ImportFailure.unreachable => Outcome.episodeMetadataUnreachable,
              ImportFailure.malformed => Outcome.episodeMetadataMalformed,
              ImportFailure.unexpectedEmpty =>
                Outcome.episodeMetadataUnexpectedEmpty,
              ImportFailure.storage => Outcome.episodeMetadataStorage,
              ImportFailure.cancelled => Outcome.episodeMetadataCancelled,
            };
          }
          _active();
          for (final season in rows.seasons ?? const <Season>[]) {
            for (final episode in season.episodes) {
              if (episode.id.series != item.id) continue;
              final target = OnDemandTarget(
                item.id.providerId,
                item.title,
                format: episode.format,
                episode: (
                  id: episode.id.providerId,
                  title: episode.title,
                  season: episode.season,
                  number: episode.number,
                ),
              );
              if (suitable(target)) return (item, target);
            }
          }
          if (secondSeries) throw Outcome.missingMedia;
        }
      }
      if (!page.hasMore || page.items.isEmpty) break;
    }
    throw Outcome.missingMedia;
  }

  Future<Outcome> run(
    ProviderLogin login,
    PlaybackCase which, {
    required bool secondSeries,
  }) async {
    _deadline = Timer(const Duration(minutes: 3), () => abort(Outcome.timeout));
    final policy = await _idle(login, preTune: false);
    final network = _network = connect(policy);
    final titles = _titles = XtreamTitles(db, network, vault, policy);
    final catalogue = _catalogue = XtreamCatalogue(
      db,
      network,
      vault,
      titles: titles,
    );
    final (item, target) = await select(
      which,
      catalogue,
      titles,
      secondSeries: secondSeries,
    );
    // Import may take minutes. Authorise again immediately before one tune.
    await _idle(login, preTune: true);
    if (!allowed(item)) throw Outcome.refused;
    final player = _player = createMpvPlayer(
      policy,
      silent: true,
      diagnostics: diagnostics,
    );
    XtreamOnDemandSession? session;
    var playing = false, seekable = false;
    final check = target == null
        ? null
        : SeekCheck(evidence, requiresHandoff: which.requiresHandoff);
    _subscriptions.add(
      player.events.listen((event) {
        if (event is PlaybackFailed ||
            event is PhaseChanged &&
                (event.phase == PlaybackPhase.stopped ||
                    event.phase == PlaybackPhase.ended)) {
          if (!_stopped.isCompleted) _stopped.complete();
        }
        if (_done.isCompleted) return;
        switch (event) {
          case PlaybackFailed(:final failure):
            _complete(
              playbackFailure(
                failure,
                diagnostics.seekAccepted,
                hasLimit: diagnostics.unsupportedResult != null,
              ),
            );
          case PhaseChanged(:final phase):
            playing = phase == PlaybackPhase.playing;
            if (phase == PlaybackPhase.stopped ||
                phase == PlaybackPhase.ended) {
              _complete(Outcome.failed);
            }
          case TracksChanged(:final audio, :final capabilities):
            evidence.audio =
                audio != null && capabilities.audio.contains(audio);
            seekable = capabilities.seek;
          case PositionChanged(:final position):
            if (!allowed(item)) return _complete(Outcome.refused);
            if (!playing) return;
            if (check == null) {
              evidence.sample(position, diagnostics.decodedFrames);
              if (evidence.result == Outcome.passed) _complete(Outcome.passed);
            } else {
              final result = check.sample(
                position,
                diagnostics.decodedFrames,
                seekable: seekable,
                delegatedOpen: diagnostics.delegatedOpen,
                delegatedRange: diagnostics.delegatedRange,
                seekAccepted: diagnostics.seekAccepted,
                seek: session!.seek,
              );
              if (result != null) _complete(result);
            }
          default:
            break;
        }
      }, onError: (Object _) => _complete(Outcome.failed)),
    );
    if (target == null) {
      final transport = XtreamLive(
        player,
        vault,
        policy,
        db,
        interactive: true,
      );
      _stop = transport.stop;
      final stream = transport.start(
        LiveChannel(item.id.providerId),
        which == PlaybackCase.liveHls
            ? LiveFormat.hls
            : LiveFormat.transportStream,
      );
      _subscriptions.add(
        stream.listen((event) {
          if (event != LiveEvent.playing && event != LiveEvent.buffering) {
            _complete(Outcome.failed);
          }
        }),
      );
    } else {
      final watch = WatchOnDemand(
        session = XtreamOnDemandSession(player, db, vault, policy),
      );
      _stop = watch.stop;
      _subscriptions.add(
        watch
            .start(target, () => allowed(item))
            .listen((_) {}, onDone: () => _complete(Outcome.failed)),
      );
    }
    // Complete the gate itself on expiry. Late player events must not seek
    // while the session is being torn down.
    final deadline = Timer(const Duration(seconds: 40), () {
      _complete(
        check?.timeout(diagnostics.delegatedRange, diagnostics.seekAccepted) ??
            evidence.timeout,
      );
    });
    try {
      return await _done.future;
    } finally {
      deadline.cancel();
    }
  }

  Future<void> close() async {
    _deadline?.cancel();
    var clean = true;
    Future<void> attempt(FutureOr<void> Function() action) async {
      try {
        await action();
      } catch (_) {
        clean = false;
      }
    }

    await attempt(() => _stop?.call());
    await attempt(() => _player?.dispose());
    if (_player != null) {
      await attempt(() => _stopped.future.timeout(const Duration(seconds: 3)));
    }
    for (final sub in _subscriptions) {
      await attempt(sub.cancel);
    }
    await attempt(account.cancel);
    await attempt(() => _catalogue?.cancel());
    await attempt(() => _titles?.dispose());
    await attempt(() => _network?.close());
    await attempt(protection.close);
    await attempt(db.close);
    await attempt(vault.clear);
    await attempt(vault.close);
    if (!clean) throw Outcome.cleanup;
  }
}

Outcome playbackFailure(
  PlayerFailure failure,
  bool? seekAccepted, {
  bool hasLimit = false,
}) => switch (failure) {
  PlayerFailure.decode when seekAccepted == false => Outcome.seekCommand,
  PlayerFailure.decode when hasLimit => Outcome.unsupported,
  PlayerFailure.videoRegistry => Outcome.videoRegistry,
  PlayerFailure.videoContext => Outcome.videoContext,
  PlayerFailure.videoTexture => Outcome.videoTexture,
  PlayerFailure.videoRenderer => Outcome.videoRenderer,
  PlayerFailure.videoSurface => Outcome.videoSurface,
  PlayerFailure.videoDraw => Outcome.videoDraw,
  // The headless verifier has no Flutter picture converter. Keep its
  // fixed output vocabulary independent of widget-only failure details.
  PlayerFailure.videoConversion ||
  PlayerFailure.videoOutput => Outcome.videoOutput,
  // The headless verifier has no audio focus outcomes. These describe
  // local output setup, never a provider refusal or a user cancellation.
  PlayerFailure.focusDenied ||
  PlayerFailure.focusService ||
  PlayerFailure.focusNative ||
  PlayerFailure.focusCleanupPending ||
  PlayerFailure.focusCleanupFailed ||
  PlayerFailure.focusChannel ||
  PlayerFailure.focusReply ||
  PlayerFailure.focusTimeout => Outcome.failed,
  PlayerFailure.authentication => Outcome.playerAuthentication,
  // #101 adds a distinct refusal that is absent on standalone main.
  _ when failure.name == 'serverRejected' => Outcome.refused,
  PlayerFailure.redirectBlocked => Outcome.blockedRedirect,
  PlayerFailure.providerLimit => Outcome.backoff,
  PlayerFailure.refused => Outcome.refused,
  PlayerFailure.transport => Outcome.transport,
  PlayerFailure.unsupported => Outcome.unsupported,
  PlayerFailure.cancelled => Outcome.cancelled,
  _ => Outcome.failed,
};
