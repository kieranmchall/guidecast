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
  StreamController<LiveEvent>? _events;

  @override
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format) {
    stop();
    final events = _events = StreamController<LiveEvent>();
    int? generation;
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
          if (!_database.containsListing(
            LibraryKey(LibraryKind.live, channel.id),
          )) {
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
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_events?.close());
    _events = null;
    _engine.stop();
  }
}

final class LocalChannels implements LiveDirectory {
  LocalChannels(this._database);
  final LocalDatabase _database;

  @override
  Stream<void> get changes => _database.changes
      .where((change) => change != DatabaseChange.favourites)
      .map<void>((_) {});

  @override
  List<LiveChoice> read(String? group, int offset, int limit) {
    final query = LibraryPage(
      LibraryKind.live,
      offset: offset,
      limit: limit,
      group: group,
    );
    final rows = group == null
        ? _database.groups(query)
        : _database.listings(query);
    return [for (final row in rows) (id: row.id, label: row.title)];
  }
}
