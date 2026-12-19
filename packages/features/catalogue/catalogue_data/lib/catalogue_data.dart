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
  VaultFailure() => ImportFailure.storage,
  DatabaseFailure.invalid => ImportFailure.malformed,
  DatabaseFailure() => ImportFailure.storage,
  _ => ImportFailure.malformed,
};

ImportCause _cause(Object error) => switch (error) {
  VaultFailure.missing => ImportCause.missing,
  VaultFailure.inaccessible => ImportCause.inaccessible,
  VaultFailure.denied => ImportCause.denied,
  VaultFailure.invalid => ImportCause.invalidLogin,
  VaultFailure.failed => ImportCause.secureStorage,
  VaultFailure.cleanupRequired => ImportCause.cleanup,
  VaultFailure.closed => ImportCause.vaultClosed,
  NetworkRefusal.redirectDisabled => ImportCause.redirectDisabled,
  NetworkRefusal.redirectLoop => ImportCause.redirectLoop,
  NetworkRefusal.redirectLimit => ImportCause.redirectLimit,
  NetworkRefusal.redirectDowngrade => ImportCause.redirectDowngrade,
  NetworkRefusal.redirectAmbiguous => ImportCause.redirectAmbiguous,
  NetworkRefusal.privateReference => ImportCause.privateReference,
  NetworkRefusal.noAddress => ImportCause.noAddress,
  NetworkRefusal.nonPublicAddress => ImportCause.nonPublicAddress,
  NetworkFailure.offline => ImportCause.offline,
  NetworkFailure.timeout => ImportCause.timeout,
  NetworkFailure.interrupted => ImportCause.interrupted,
  NetworkFailure.refused => ImportCause.refused,
  NetworkFailure.tls => ImportCause.tls,
  NetworkFailure.invalidResponse => ImportCause.invalidResponse,
  NetworkFailure.cancelled => ImportCause.cancelled,
  NetworkFailure.closed => ImportCause.clientClosed,
  DatabaseFailure.busy => ImportCause.busy,
  DatabaseFailure.storage => ImportCause.storage,
  DatabaseFailure.migration => ImportCause.migration,
  DatabaseFailure.invalid => ImportCause.invalidData,
  DatabaseFailure.closed => ImportCause.closed,
  DatabaseFailure.finished => ImportCause.finished,
  ImportFailure.unexpectedEmpty => ImportCause.empty,
  ImportFailure.malformed || FormatException() => ImportCause.malformed,
  _ => ImportCause.unknown,
};

ImportIssue libraryOpenIssue(Object error) =>
    ImportIssue(ImportStep.open, _cause(error), ImportFailure.storage);

final class XtreamCatalogue implements CatalogueRepository {
  XtreamCatalogue(
    this._database,
    this._network,
    this._vault, {
    this.titles,
    this.detailedImportErrors = false,
    DateTime Function() now = DateTime.now,
  }) : _now = now;
  // The host displays typed diagnostics. Headless consumers retain their
  // existing ImportFailure and CatalogueStage verifier vocabulary.
  final bool detailedImportErrors;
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
    } on DatabaseFailure catch (error) {
      if (detailedImportErrors) {
        throw ImportIssue(
          ImportStep.read,
          _cause(error),
          ImportFailure.storage,
        );
      }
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
    if (_writing != null) {
      if (detailedImportErrors) {
        throw const ImportIssue(
          ImportStep.open,
          ImportCause.busy,
          ImportFailure.storage,
        );
      }
      throw ImportFailure.storage;
    }
    var step = ImportStep.open;
    ImportCause? refusal;
    SectionLoad? tx;
    try {
      final kind = _kind(shelf);
      final hadListings = (_database.count(kind) ?? 0) > 0;
      final hadGroups = _database
          .groups(LibraryPage(kind, limit: 1, includeHidden: true))
          .isNotEmpty;
      tx = _writing = _database.beginLoad(kind);
      step = ImportStep.login;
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
        step = categories ? ImportStep.groups : ImportStep.listings;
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
          if (response.status != 200) {
            refusal = switch (response.status) {
              401 => ImportCause.unauthorized,
              403 => ImportCause.forbidden,
              _ => ImportCause.provider,
            };
            throw refusal == ImportCause.provider
                ? ImportFailure.unreachable
                : ImportFailure.denied;
          }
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
        } on NetworkFailure catch (error) {
          if (error == NetworkFailure.refused && call.refusal != null) {
            refusal = _cause(call.refusal!);
          }
          rethrow;
        } finally {
          call.cancel();
          _call = null;
        }
      }
      _check();
      step = ImportStep.publish;
      onStage?.call(CatalogueStage.publication);
      if ((hadListings && count == 0) || (hadGroups && groups == 0)) {
        throw ImportFailure.unexpectedEmpty;
      }
      await tx.finish(success: _now().toUtc());
    } catch (error) {
      final failure = _importFailure(error);
      if (detailedImportErrors && !_closed) {
        throw ImportIssue(step, refusal ?? _cause(error), failure);
      }
      throw failure;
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
