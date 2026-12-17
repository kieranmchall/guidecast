import 'dart:typed_data';

enum Shelf { live, movies, series }

enum ImportFailure implements Exception {
  unreachable,
  denied,
  malformed,
  unexpectedEmpty,
  storage,
  blocked,
  cancelled,
}

typedef ListingId = ({Shelf shelf, String providerId});

/// A display projection, never a playable address or provider payload.
final class Listing {
  const Listing(
    this.id,
    this.title, {
    this.summary,
    this.format,
    this.year,
    this.rating,
    this.groups = const [],
  });
  final ListingId id;
  final String title;
  final List<String> groups;
  final String? summary, format, year, rating;
  String? get subtitle {
    final parts = [
      if (year != null) year,
      if (rating != null) 'Rating $rating',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

final class ListingPage {
  ListingPage(
    this.shelf,
    this.offset,
    this.total,
    Iterable<Listing> values, {
    this.lastSuccess,
    int? savedTotal,
  }) : savedTotal = savedTotal ?? total,
       items = List.unmodifiable(values);
  final Shelf shelf;
  final int offset;

  /// A missing snapshot differs from a successful empty publication.
  final int? total;

  /// Full published section size, independent of the current filter.
  final int? savedTotal;
  final DateTime? lastSuccess;
  String get updated {
    final date = lastSuccess?.toUtc();
    if (date == null)
      return total == null ? 'Never updated' : 'Update time unknown';
    return 'Updated ${date.toIso8601String().substring(0, 16).replaceFirst('T', ' ')} UTC';
  }

  final List<Listing> items;
  String get range => '${offset + 1}–${offset + items.length} of $total';
  bool get hasMore => offset + items.length < (total ?? 0);
  bool get hasPrevious => offset > 0;
}

abstract interface class CatalogueRepository {
  Stream<void> get changes;
  ListingPage read(Shelf shelf, int offset, int limit, {String? group});
  Stream<int> importSection(Shelf shelf);
  void cancel();
}

typedef MovieDetails = ({
  String? summary,
  String? year,
  String? duration,
  String? rating,
});

abstract interface class MovieRepository {
  bool visible(Listing movie);
  MovieDetails? cached(Listing movie);
  Future<MovieDetails> refresh(Listing movie);
  Future<Uint8List?> poster(Listing movie);
  void dispose();
}
