import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:network_core/network_core.dart';
import 'package:vault_core/vault_core.dart';
import 'package:xml/xml_events.dart';

part 'src/xmltv.dart';
part 'src/schedule.dart';
part 'src/extra.dart';

GuideFailure _readError(Object error) => switch (error) {
  DatabaseFailure.busy => GuideFailure.readBusy,
  DatabaseFailure.invalid => GuideFailure.readInvalid,
  DatabaseFailure.closed => GuideFailure.readClosed,
  _ => GuideFailure.read,
};

GuideFailure _stageError(Object error) => switch (error) {
  DatabaseFailure.busy => GuideFailure.stageBusy,
  GuideWriteFailure.full => GuideFailure.stageFull,
  DatabaseFailure.invalid => GuideFailure.stageInvalid,
  DatabaseFailure.closed => GuideFailure.stageClosed,
  _ => GuideFailure.stage,
};

final class ProviderGuide implements GuideRepository, CorrectionRepository {
  ProviderGuide(
    this._db,
    this._network,
    this._vault, {
    DateTime Function() now = DateTime.now,
  }) : _now = now;
  final LocalDatabase _db;
  final NetworkClient _network;
  final CredentialVault _vault;
  final DateTime Function() _now;
  static const _source = GuideSource.provider;
  late final _transfer = GuideTransfer(_network, now: _now);
  Future<void>? _pending;
  BatchLoad<GuideEntry>? _load;
  bool _closed = false;

  @override
  DateTime? get lastSuccess {
    try {
      return _db.guideSuccess(_source);
    } catch (error) {
      throw _readError(error);
    }
  }

  Station _station(StationKey key) =>
      (feed: ScheduleFeed.values.byName(key.source.name), id: key.id);
  GuideSource _feed(ScheduleFeed feed) => GuideSource.values.byName(feed.name);

  @override
  ScheduleCorrection settings(String live) {
    try {
      return _settings(live);
    } on GuideFailure {
      rethrow;
    } catch (error) {
      throw _readError(error);
    }
  }

  ScheduleCorrection _settings(String live) {
    final value = _db.guideSettings(live);
    if (value == null) throw GuideFailure.denied;
    final manual = value.manual;
    final id = _db.guideIdFor(live);
    // Never fill a gap in an existing station with another feed.
    final automatic = id == null
        ? null
        : _db.hasStation(_source, id)
        ? (feed: ScheduleFeed.provider, id: id)
        : _db.hasStation(GuideSource.extra, id)
        ? (feed: ScheduleFeed.extra, id: id)
        : null;
    return ScheduleCorrection(
      manual: manual == null ? null : _station(manual),
      automatic: automatic,
      missing: manual != null && !_db.hasStation(manual.source, manual.id),
      provider: value.provider,
      extra: value.extra,
      channel: value.channel,
    );
  }

  @override
  void save(
    String live,
    Station? manual,
    int provider,
    int extra,
    int channel,
  ) {
    if (manual != null && !_db.hasStation(_feed(manual.feed), manual.id))
      throw GuideFailure.unavailable;
    _db.saveGuideSettings(
      live,
      GuideSettings(
        manual: manual == null
            ? null
            : (source: _feed(manual.feed), id: manual.id),
        provider: provider,
        extra: extra,
        channel: channel,
      ),
    );
  }

  List<Programme> _list(
    ScheduleCorrection rule,
    Station key,
    DateTime from,
    DateTime until,
  ) {
    final delta = rule.adjustment(key.feed);
    final window = GuideWindow(
      _feed(key.feed),
      key.id,
      from.toUtc().subtract(delta),
      until.toUtc().subtract(delta),
    );
    return List.unmodifiable(
      _db
          .programmes(window)
          .map(
            (p) => rule.project(
              key.feed,
              p.title,
              p.start,
              p.end,
              description: p.description,
            ),
          ),
    );
  }

  @override
  List<MatchPreview> search(
    String live,
    String query,
    int offset,
    DateTime at,
  ) {
    final rule = settings(live);
    final from = at.toUtc();
    final until = from.add(const Duration(days: 1));
    // Use the same bounded projection as the timeline so overlapping
    // programmes and gaps have consistent precedence in search results.
    Programme? preview(Station key) => scheduleSlots(
      from,
      until,
      _list(rule, key, from, until),
    ).map((slot) => slot.show).whereType<Programme>().firstOrNull;

    return [
      for (final match in _db.findStations(query, offset))
        (
          station: _station(match.key),
          name: match.name,
          programme: preview(_station(match.key)),
        ),
    ];
  }

  @override
  List<Programme> read(String channel, DateTime from, DateTime until) {
    try {
      final rule = _settings(channel);
      final key = rule.selected;
      if (rule.missing || key == null) return const [];
      return _list(rule, key, from, until);
    } catch (error) {
      // Locked and unmapped channels have no public listings.
      if (error == GuideFailure.denied) return const [];
      throw _readError(error);
    }
  }

  @override
  Future<void> refresh() =>
      _pending ??= _refresh().whenComplete(() => _pending = null);

  Future<void> _refresh() async {
    if (_closed) throw GuideFailure.cancelled;
    try {
      final BatchLoad<GuideEntry> tx;
      try {
        tx = _load = _db.beginGuideLoad(_source);
      } catch (error) {
        throw _stageError(error);
      }

      final ProviderCredentials credentials;
      try {
        credentials = await _vault.read(VaultKey.login);
      } catch (error) {
        throw switch (error) {
          VaultFailure.missing => GuideFailure.loginMissing,
          VaultFailure.denied => GuideFailure.loginDenied,
          VaultFailure.invalid => GuideFailure.loginInvalid,
          VaultFailure.cleanupRequired => GuideFailure.loginCleanup,
          VaultFailure.inaccessible => GuideFailure.loginUnavailable,
          VaultFailure.closed => GuideFailure.loginClosed,
          _ => GuideFailure.credentials,
        };
      }
      await _transfer._import(credentials, tx);
      if (_closed) throw GuideFailure.cancelled;
      try {
        await tx.finish(success: _now().toUtc());
      } catch (error) {
        throw switch (error) {
          DatabaseFailure.busy => GuideFailure.commitBusy,
          GuideWriteFailure.full => GuideFailure.commitFull,
          DatabaseFailure.closed => GuideFailure.commitClosed,
          // GuideLoad validates usable stations and spans before publishing.
          DatabaseFailure.invalid => GuideFailure.invalid,
          _ => GuideFailure.commit,
        };
      }
    } catch (_) {
      if (_closed) throw GuideFailure.cancelled;
      rethrow;
    } finally {
      final previous = _load;
      _load = null;
      previous?.rollback();
    }
  }

  @override
  void cancel() {
    _closed = true;
    _transfer.cancel();
    _load?.rollback();
  }
}

/// Stream only validated batches to the caller. Private verification can
/// discard these as they arrive, without persisting a real schedule.
final class GuideTransfer {
  GuideTransfer(this._network, {DateTime Function() now = DateTime.now})
    : _now = now;
  final DateTime Function() _now;
  GuideDataProblem? _problem;
  GuideDataProblem? get problem => _problem;
  final NetworkClient _network;
  NetworkCall? _call;
  DeferredRedirect? _deferred;
  bool _closed = false;
  void cancel() {
    _closed = true;
    _deferred = null;
    _call?.cancel();
  }

  void _check() {
    if (_closed) throw GuideFailure.cancelled;
  }

  /// Preserve the standalone verifier's fixed transport categories.
  /// The repository consumes the precise reasons from [_import] directly.
  Future<void> import(
    ProviderCredentials credentials,
    BatchLoad<GuideEntry> tx,
  ) async {
    try {
      await _import(credentials, tx);
    } on GuideRetryAfter {
      throw GuideFailure.unavailable;
    } on GuideFailure catch (error) {
      throw switch (error) {
        GuideFailure.denied || GuideFailure.cancelled => error,
        GuideFailure.invalid ||
        GuideFailure.timestamp ||
        GuideFailure.limit ||
        GuideFailure.parsing ||
        GuideFailure.loginInvalid => GuideFailure.invalid,
        _ => GuideFailure.unavailable,
      };
    }
  }

  Future<void> _import(
    ProviderCredentials credentials,
    BatchLoad<GuideEntry> tx,
  ) async {
    try {
      final base = Uri.parse(credentials.server);
      final uri = base.replace(
        path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/xmltv.php',
        queryParameters: {
          'username': credentials.username,
          'password': credentials.password,
        },
      );
      return await _fetch(
        uri,
        SecretEchoCheck([credentials.username, credentials.password]),
        tx,
        provider: true,
      );
    } on FormatException {
      throw GuideFailure.loginInvalid;
    }
  }

  Future<void> _fetch(
    Uri uri,
    SecretEchoCheck echoes,
    BatchLoad<GuideEntry> tx, {
    bool provider = false,
  }) async {
    _check();
    if (_call != null) throw GuideFailure.download;
    _problem = null;
    var parsing = false;
    try {
      final pending = _deferred;
      if (pending != null && _now().toUtc().isBefore(pending.until))
        throw GuideRetryAfter(GuideFailure.redirectWait, pending.until);
      _deferred = null;
      final call = _call = _network.send(
        NetworkRequest(
          uri,
          callerRetryClock: provider ? _now : null,
          resume: pending,
        ),
      );
      final response = await call.response;
      _check();
      if (provider && response.deferred != null) {
        _deferred = response.deferred;
        throw GuideRetryAfter(
          GuideFailure.redirectWait,
          response.deferred!.until,
        );
      }
      if (response.status != 200) {
        final failure = switch (response.status) {
          401 || 403 => GuideFailure.denied,
          408 || 504 => GuideFailure.timeout,
          429 => GuideFailure.limited,
          500 || 502 || 503 => GuideFailure.outage,
          _ => GuideFailure.response,
        };
        if (provider && failure.transient) {
          final until = response.headers.retryAfter(_now().toUtc());
          if (until != null) throw GuideRetryAfter(failure, until);
        }
        throw failure;
      }
      parsing = true;
      await _parse(response.bytes, echoes, tx);
      _check();
    } on GuideDataProblem catch (problem) {
      if (_closed) throw GuideFailure.cancelled;
      _problem = problem;
      if (!provider) throw GuideFailure.invalid;
      throw switch (problem) {
        GuideDataProblem.document => GuideFailure.invalid,
        GuideDataProblem.timestamp => GuideFailure.timestamp,
        GuideDataProblem.limit => GuideFailure.limit,
      };
    } on GuideFailure {
      rethrow;
    } on GuideRetryAfter {
      rethrow;
    } on NetworkFailure catch (error) {
      if (_closed) throw GuideFailure.cancelled;
      throw switch (error) {
        NetworkFailure.timeout => GuideFailure.timeout,
        NetworkFailure.offline => GuideFailure.unavailable,
        NetworkFailure.interrupted => GuideFailure.interrupted,
        NetworkFailure.invalidResponse => GuideFailure.response,
        NetworkFailure.cancelled => GuideFailure.cancelled,
        NetworkFailure.closed => GuideFailure.serviceClosed,
        NetworkFailure.refused => GuideFailure.refused,
        NetworkFailure.tls => GuideFailure.tls,
      };
    } catch (error) {
      if (_closed) throw GuideFailure.cancelled;
      if (parsing && error is FormatException) throw GuideFailure.invalid;
      throw parsing ? GuideFailure.parsing : GuideFailure.download;
    } finally {
      _call?.cancel();
      _call = null;
    }
  }
}

// HTTP may already have decompressed the response. Detect gzip in the
// actual bytes, even when the magic number spans two network deliveries.
Stream<List<int>> _unpack(Stream<List<int>> bytes) async* {
  final parts = StreamIterator(bytes);
  try {
    final first = <int>[];
    while (first.length < 2 && await parts.moveNext()) {
      first.addAll(parts.current);
    }
    Stream<List<int>> body() async* {
      yield first;
      while (await parts.moveNext()) {
        yield parts.current;
      }
    }

    final compressed =
        first.length >= 2 && first.first == 31 && first[1] == 139;
    final stream = compressed ? gzip.decoder.bind(body()) : body();
    await for (final chunk in stream) {
      const maximum = 64 * 1024;
      for (var index = 0; index < chunk.length; index += maximum) {
        yield chunk.sublist(index, (index + maximum).clamp(0, chunk.length));
      }
    }
  } finally {
    await parts.cancel();
  }
}
