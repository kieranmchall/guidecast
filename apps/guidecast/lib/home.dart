import 'package:database_core/database_core.dart';
import 'package:library_application/home.dart';
import 'package:library_data/home.dart';
import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_domain/search.dart';
import 'package:playback_domain/playback_domain.dart';

/// Continue Watching needs a playable stream, unlike an ordinary shortcut
/// to details. Use today's cached format, not the one at the last checkpoint.
ObserveHome homeFeed(
  LocalDatabase database,
  bool Function(FavouriteId) allowed,
) => ObserveHome(
  LocalHome(
    database,
    supported: (row) => OnDemandTarget(
      row.episodeId ?? row.listing.id,
      row.episodeTitle ?? row.title,
      format: row.format,
    ).supported,
  ),
  (card) => allowed(card.item),
);

/// Home and Search share the artwork and detail lookup for local titles.
SearchHit homeDestination(HomeCard card) => (
  kind: switch (card.item.family) {
    GroupFamily.live => SearchKind.channel,
    GroupFamily.movies => SearchKind.movie,
    GroupFamily.series => SearchKind.series,
  },
  id: card.item.id,
  title: card.title,
  channel: null,
  start: null,
  slot: null,
);
