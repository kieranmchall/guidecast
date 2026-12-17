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
  late final _transfer = GuideTransfer(_network);
  BatchLoad<GuideEntry>? _load;
  bool _closed = false;

  @override
  DateTime? get lastSuccess => _db.guideSuccess(_source);

  Station _station(StationKey key) =>
      (feed: ScheduleFeed.values.byName(key.source.name), id: key.id);
  GuideSource _feed(ScheduleFeed feed) => GuideSource.values.byName(feed.name);

  @override
  ScheduleCorrection settings(String live) {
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
      final rule = settings(channel);
      final key = rule.selected;
      if (rule.missing || key == null) return const [];
      return _list(rule, key, from, until);
    } on DatabaseFailure {
      throw GuideFailure.storage;
    } on GuideFailure catch (e) {
      if (e == GuideFailure.denied) return const [];
      rethrow;
    }
  }

  @override
  Future<void> refresh() async {
    if (_closed) throw GuideFailure.cancelled;
    if (_load != null) throw GuideFailure.storage;
    try {
      final tx = _load = _db.beginGuideLoad(_source);
      final credentials = await _vault.read(VaultKey.login);
      await _transfer.import(credentials, tx);
      await tx.finish(success: _now().toUtc());
    } on VaultFailure {
      throw GuideFailure.denied;
    } on DatabaseFailure catch (error) {
      if (_closed) throw GuideFailure.cancelled;
      throw error == DatabaseFailure.invalid
          ? GuideFailure.invalid
          : GuideFailure.storage;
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
  GuideTransfer(this._network);
  GuideDataProblem? _problem;
  GuideDataProblem? get problem => _problem;
  final NetworkClient _network;
  NetworkCall? _call;
  bool _closed = false;
  void cancel() {
    _closed = true;
    _call?.cancel();
  }

  void _check() {
    if (_closed) throw GuideFailure.cancelled;
  }

  Future<void> import(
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
      );
    } on FormatException {
      throw GuideFailure.invalid;
    }
  }

  Future<void> _fetch(
    Uri uri,
    SecretEchoCheck echoes,
    BatchLoad<GuideEntry> tx,
  ) async {
    _check();
    if (_call != null) throw GuideFailure.unavailable;
    _problem = null;
    try {
      final call = _call = _network.send(NetworkRequest(uri));
      final response = await call.response;
      if (response.status == 401 || response.status == 403)
        throw GuideFailure.denied;
      if (response.status != 200) throw GuideFailure.unavailable;
      await _parse(response.bytes, echoes, tx);
      _check();
    } on GuideDataProblem catch (problem) {
      if (_closed) throw GuideFailure.cancelled;
      _problem = problem;
      throw GuideFailure.invalid;
    } on GuideFailure {
      rethrow;
    } on NetworkFailure {
      throw _closed ? GuideFailure.cancelled : GuideFailure.unavailable;
    } on DatabaseFailure catch (error) {
      if (_closed) throw GuideFailure.cancelled;
      throw error == DatabaseFailure.invalid
          ? GuideFailure.invalid
          : GuideFailure.storage;
    } catch (_) {
      throw _closed ? GuideFailure.cancelled : GuideFailure.invalid;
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
