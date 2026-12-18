import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:network_core/network_core.dart';
import 'package:vault_core/vault_core.dart';

import 'src/xtream.dart';

part 'src/titles.dart';
part 'src/series.dart';

LibraryKind _kind(Shelf shelf) => switch (shelf) {
  Shelf.live => LibraryKind.live,
  Shelf.movies => LibraryKind.movies,
  Shelf.series => LibraryKind.series,
};

/// Keep the closure sent to the worker free of clients and native handles.
Future<(ArrayDecoder, List<LibraryRow>)> _decode(
  ArrayDecoder decoder,
  String text,
) => Isolate.run(() => (decoder, decoder.accept(text)));

Stream<String> _chunks(Stream<List<int>> stream) async* {
  const limit = 128 * 1024;
  final buffer = StringBuffer();
  await for (final text in utf8.decoder.bind(stream)) {
    var offset = 0;
    while (offset < text.length) {
      final end = (offset + limit - buffer.length).clamp(offset, text.length);
      buffer.write(text.substring(offset, end));
      offset = end;
      if (buffer.length == limit) {
        yield buffer.toString();
        buffer.clear();
      }
    }
  }
  if (buffer.isNotEmpty) yield buffer.toString();
}

/// A fixed stage only. No request, item or provider values are exposed.
enum CatalogueStage { groups, listings, publication }

ImportFailure _importFailure(Object error) => switch (error) {
  ImportFailure reason => reason,
  NetworkFailure.refused || NetworkFailure.tls => ImportFailure.blocked,
  NetworkFailure.closed || NetworkFailure.cancelled => ImportFailure.cancelled,
  NetworkFailure() => ImportFailure.unreachable,
  VaultFailure() => ImportFailure.denied,
  DatabaseFailure.invalid => ImportFailure.malformed,
  DatabaseFailure() => ImportFailure.storage,
  _ => ImportFailure.malformed,
};

final class XtreamCatalogue implements CatalogueRepository {
  XtreamCatalogue(
    this._database,
    this._network,
    this._vault, {
    this.titles,
    DateTime Function() now = DateTime.now,
  }) : _now = now;
  final XtreamTitles? titles;
  final DateTime Function() _now;
  final LocalDatabase _database;
  final NetworkClient _network;
  final CredentialVault _vault;
  NetworkCall? _call;
  SectionLoad? _writing;
  bool _closed = false;

  @override
  Stream<void> get changes => _database.changes.map<void>((_) {});

  Listing _project(Shelf shelf, ListingRow row) {
    final item = Listing(
      (shelf: shelf, providerId: row.id),
      row.title,
      groups: row.groups,
      summary: row.summary,
      format: row.format,
      year: row.year,
      rating: row.rating,
    );
    if (shelf != Shelf.live) titles?._remember(item, row.artwork);
    return item;
  }

  /// An off-page shortcut can request the same projection as a grid cell.
  /// Resolve its current identity through the filtered index. Never transfer
  /// an artwork path into the view or fall back to a title-only lookup.
  Listing? resolvePoster(ListingId id, String title) {
    if (_closed || id.shelf == Shelf.live) return null;
    try {
      final row = _database.search.listing(
        LibraryKey(_kind(id.shelf), id.providerId),
      );
      if (row == null || row.title != title) return null;
      return _project(id.shelf, row);
    } on DatabaseFailure {
      // Match the existing missing-poster fallback on local read failures.
      return null;
    }
  }

  @override
  ListingPage read(Shelf shelf, int offset, int limit, {String? group}) {
    try {
      final kind = _kind(shelf);
      final total = _database.visibleCount(kind, group: group);
      final start = offset > 0 && offset >= (total ?? 0) ? 0 : offset;
      final rows = _database.listings(
        LibraryPage(kind, offset: start, limit: limit, group: group),
      );

      return ListingPage(
        shelf,
        start,
        total,
        rows.map((row) => _project(shelf, row)),
        savedTotal: _database.count(kind),
        lastSuccess: _database.lastSuccess(kind),
      );
    } on DatabaseFailure {
      throw ImportFailure.storage;
    }
  }

  void _check() {
    if (_closed) throw ImportFailure.cancelled;
  }

  @override
  Stream<int> importSection(
    Shelf shelf, {
    void Function(CatalogueStage)? onStage,
  }) async* {
    _check();
    if (_writing != null) throw ImportFailure.storage;
    SectionLoad? tx;
    try {
      final kind = _kind(shelf);
      final hadListings = (_database.count(kind) ?? 0) > 0;
      final hadGroups = _database
          .groups(LibraryPage(kind, limit: 1, includeHidden: true))
          .isNotEmpty;
      tx = _writing = _database.beginLoad(kind);
      final login = await _vault.read(VaultKey.login);
      final base = Uri.parse(login.server);
      final family = switch (shelf) {
        Shelf.live => 'live',
        Shelf.movies => 'vod',
        Shelf.series => 'series',
      };
      var count = 0;
      var groups = 0;
      for (final categories in [true, false]) {
        _check();
        onStage?.call(
          categories ? CatalogueStage.groups : CatalogueStage.listings,
        );
        final action = categories
            ? 'get_${family}_categories'
            : shelf == Shelf.series
            ? 'get_series'
            : 'get_${family}_streams';
        final uri = base.replace(
          path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/player_api.php',
          queryParameters: {
            'username': login.username,
            'password': login.password,
            'action': action,
          },
        );
        final call = _call = _network.send(NetworkRequest(uri));
        try {
          final response = await call.response;
          if (response.status == 401 || response.status == 403)
            throw ImportFailure.denied;
          if (response.status != 200) throw ImportFailure.unreachable;
          var decoder = ArrayDecoder(XtreamMapper(shelf, categories, login));
          await for (final chunk in _chunks(response.bytes)) {
            _check();
            final (next, rows) = await _decode(decoder, chunk);
            decoder = next;
            for (var i = 0; i < rows.length; i += ChannelBatch.maximum) {
              _check();
              final batch = rows.skip(i).take(ChannelBatch.maximum).toList();
              await tx.add(batch);
              _check();
              if (categories) {
                groups += batch.length;
              } else {
                count += batch.length;
                yield count;
              }
              await Future<void>.delayed(Duration.zero);
            }
          }
          if (!decoder.complete) throw ImportFailure.malformed;
        } finally {
          call.cancel();
          _call = null;
        }
      }
      _check();
      onStage?.call(CatalogueStage.publication);
      if ((hadListings && count == 0) || (hadGroups && groups == 0)) {
        throw ImportFailure.unexpectedEmpty;
      }
      await tx.finish(success: _now().toUtc());
    } catch (error) {
      throw _importFailure(error);
    } finally {
      tx?.rollback();
      _writing = null;
    }
  }

  @override
  void cancel() {
    _closed = true;
    _call?.cancel();
    _writing?.rollback();
  }
}
