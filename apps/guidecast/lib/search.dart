import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:database_core/database_core.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:guide_application/guide_application.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_presentation/guide_presentation.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_presentation/playback_presentation.dart';

import 'guidecast.dart';

/// Keep Search mounted underneath each destination. The captured source is
/// scoped to this session and must approve the original selection each time.
Future<void> openSearchResult(
  BuildContext context,
  SearchHit hit, {
  required StoredSearch source,
  required bool Function() current,
  required GuidecastSession session,
  required ProviderGuide guide,
  required GcVideoSurface surface,
  required DateTime Function() now,
  required CatalogueList Function(Shelf) catalogue,
  required SelectProgramme selection,
  required bool Function(String) available,
  required void Function(String, String)? onTune,
  required GcVideoSurface? preview,
}) async {
  bool allowed() => current() && source.allows(hit);
  if (!allowed()) return;
  if (hit.kind == SearchKind.movie || hit.kind == SearchKind.series) {
    final movie = hit.kind == SearchKind.movie;
    final shelf = movie ? Shelf.movies : Shelf.series;
    final row = session.database.search.listing(
      LibraryKey(movie ? LibraryKind.movies : LibraryKind.series, hit.id),
    );
    if (row == null || row.title != hit.title) return;
    await catalogue(shelf).openSaved(
      context,
      Listing(
        (shelf: shelf, providerId: row.id),
        row.title,
        groups: row.groups,
        summary: row.summary,
        format: row.format,
        year: row.year,
        rating: row.rating,
      ),
      allowed,
    );
    return;
  }

  var active = true;
  bool accessible(String id) =>
      active && id == hit.id && allowed() && available(id);
  if (!accessible(hit.id)) return;
  final window = WatchGuideWindow(
    LocalSchedule(
      session.database,
      guide,
      session.network,
      session.vault,
      session.origins,
      onlyChannel: hit.id,
    ),
    now: now,
  );
  final navigation = ScheduleNavigation();
  final memory = GcBrowseMemory();
  try {
    await GcTheatre.open(
      context,
      (close) => GcBack(
        onBack: () {
          if (!navigation.back()) close();
        },
        child: GcBrowseShell(
          section: GcSymbol.live,
          memory: memory,
          items: [
            (
              label: 'Back to Search',
              icon: GcSymbol.search,
              open: close,
              focus: null,
            ),
          ],
          child: LiveBrowser(
            session: session.playback,
            searchAccess: (id, label) =>
                label == (hit.channel ?? hit.title) && accessible(id),
            surface: surface,
            openSettings: close,
            channels: (play, video) => GcGuideViewport(
              child: ScheduleBrowser(
                window: window,
                exitToSearch: close,
                initialSlot: hit.start == null
                    ? null
                    : (id: hit.id, at: hit.start!),
                preview: preview ?? video,
                openPreview: preview == null && video != null
                    ? selection.preview(play)
                    : null,
                navigation: navigation,
                allowed: accessible,
                onTune: (id, label) {
                  if (accessible(id))
                    selection.activate(id, label, onTune ?? play);
                },
              ),
            ),
          ),
        ),
      ),
    );
  } finally {
    active = false;
    window.dispose();
  }
}
