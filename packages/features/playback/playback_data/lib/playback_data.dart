import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:vault_core/vault_core.dart';

/// Borrows the host's one engine. Never save an address between attempts.
final class XtreamLive implements LiveTransport {
  XtreamLive(this._engine, this._vault, this._policy, this._database);
  final LocalDatabase _database;
  final PlayerEngine _engine;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  StreamSubscription<PlayerEvent>? _subscription;
  StreamSubscription<DatabaseChange>? _membership;
  StreamController<LiveEvent>? _events;

  @override
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format) {
    stop();
    final events = _events = StreamController<LiveEvent>();
    int? generation;
    final key = LibraryKey(LibraryKind.live, channel.id);
    bool permitted() {
      try {
        return _database.containsListing(key);
      } catch (_) {
        return false;
      }
    }

    // A refresh may move a playing channel into a protected group. Invalidate
    // the engine even while source resolution is waiting for secure storage.
    _membership = _database.changes.listen((change) {
      if (events.isClosed ||
          change == DatabaseChange.favourites ||
          change == DatabaseChange.guide ||
          permitted())
        return;
      events.add(LiveEvent.blocked);
      stop();
    });
    _subscription = _engine.events.listen((event) {
      if (events.isClosed || event.generation != generation) return;
      switch (event) {
        case PlaybackFailed(:final failure):
          events.add(_failure(failure));
        case PhaseChanged(phase: PlaybackPhase.playing):
          events.add(LiveEvent.playing);
        case PhaseChanged(phase: PlaybackPhase.buffering):
          events.add(LiveEvent.buffering);
        case PhaseChanged(phase: PlaybackPhase.ended):
          events.add(LiveEvent.interrupted);
        default:
          break;
      }
    });
    Future<void> open() async {
      try {
        generation = await _engine.open(MediaKind.live, (tune) async {
          final credentials = await _vault.read(VaultKey.login);
          if (!tune.active || events.isClosed) throw PlayerFailure.cancelled;
          // A refresh can remove the channel while the vault or retry timer
          // is pending. Check the current library on every resolution.
          if (!permitted()) {
            throw PlayerFailure.refused;
          }
          final base = Uri.parse(credentials.server);
          if (!_policy.allows(base) ||
              base.hasQuery ||
              [
                credentials.username,
                credentials.password,
              ].any((part) => part.isEmpty || part == '.' || part == '..')) {
            throw PlayerFailure.refused;
          }
          final hls = format == LiveFormat.hls;
          final uri = base.replace(
            pathSegments: [
              ...base.pathSegments.where((segment) => segment.isNotEmpty),
              'live',
              credentials.username,
              credentials.password,
              '${channel.id}.${hls ? 'm3u8' : 'ts'}',
            ],
          );
          if (!_policy.allowsForwarding(base, uri)) throw PlayerFailure.refused;
          return MediaSource(
            uri,
            hls ? StreamFormat.hls : StreamFormat.transportStream,
            permitsHandoff: (target) {
              // Only an opaque provider-issued path, never a copied login.
              // Reject nested escapes, query parameters and credential echoes.
              if (target.hasQuery || target.path.isEmpty || target.path == '/')
                return false;
              final decoded = Uri.decodeComponent(target.toString());
              if (decoded.contains('%')) return false;
              for (final field in [
                credentials.username,
                credentials.password,
              ]) {
                if (decoded.contains(field) ||
                    target.toString().contains(field))
                  return false;
              }
              return true;
            },
          );
        });
        if (!events.isClosed) events.add(LiveEvent.playing);
      } catch (error) {
        if (!events.isClosed) events.add(_failure(error));
      }
    }

    unawaited(open());
    return events.stream;
  }

  LiveEvent _failure(Object error) => switch (error) {
    PlayerFailure.authentication => LiveEvent.rejected,
    PlayerFailure.refused => LiveEvent.blocked,
    PlayerFailure.unsupported || PlayerFailure.decode => LiveEvent.incompatible,
    PlayerFailure.transport => LiveEvent.interrupted,
    _ => LiveEvent.failed,
  };

  @override
  void stop() {
    unawaited(_membership?.cancel());
    _membership = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_events?.close());
    _events = null;
    _engine.stop();
  }
}
