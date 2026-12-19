import 'dart:async';

import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show BuildContext, Widget;
import 'package:guide_application/guide_application.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_presentation/guide_presentation.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_presentation/playback_presentation.dart';

import 'guidecast.dart';

/// Keep Home or Search mounted underneath each destination. The captured source is
/// scoped to this session and must approve the original selection each time.
Future<void> openLocalResult(
  BuildContext context,
  SearchHit hit, {
  required StoredSearch source,
  required bool fromHome,
  required String? resumeEpisode,
  required bool Function() current,
  required GuidecastSession session,
  required ProviderGuide guide,
  required GcVideoSurface surface,
  required DateTime Function() now,
  required CatalogueList Function(Shelf) catalogue,
  required Widget Function(String id, String title) playbackFavourite,
  required SelectProgramme selection,
  required bool Function(String) available,
  required LiveBrowserHandoff handoff,
  required bool Function(String id, String label) guideAccess,
  required Future<bool> Function(BuildContext, String, bool Function())?
  showGroup,
  required void Function(String, String)? onTune,
  required GcVideoSurface? preview,
}) async {
  if (!current()) return;
  final row = source.resolve(hit);
  if (row == null) return;
  // A route may outlive the original query. Rechecks in synchronous view
  // callbacks must conceal the result immediately, even on storage failure.
  SearchFailure? failure;
  bool allowed() {
    if (failure != null) return false;
    try {
      return current() && source.allows(hit);
    } catch (error) {
      failure = error is SearchFailure ? error : SearchFailure.unknown;
      return false;
    }
  }

  if (hit.kind == SearchKind.movie || hit.kind == SearchKind.series) {
    final movie = hit.kind == SearchKind.movie;
    final shelf = movie ? Shelf.movies : Shelf.series;
    final browser = catalogue(shelf);
    final item = Listing(
      (shelf: shelf, providerId: row.id),
      row.title,
      groups: row.groups,
      summary: row.summary,
      format: row.format,
      year: row.year,
      rating: row.rating,
    );
    await browser.openSaved(
      context,
      item,
      allowed,
      // Hidden, unsaved titles can still be found and favourited in Search.
      // Fetch only for a library-visible series, never for a direct resume.
      loadMissing:
          shelf == Shelf.series &&
          resumeEpisode == null &&
          (fromHome || browser.bloc.titles?.visible(item) == true),
      resumeEpisode: resumeEpisode,
    );
    if (failure case final error?) throw error;
    return;
  }

  var active = true, transferred = false;
  bool accessible(String id) {
    if (!active || id != hit.id || !allowed()) return false;
    try {
      return available(id);
    } catch (error) {
      failure = error is SearchFailure ? error : SearchFailure.unknown;
      return false;
    }
  }

  void stopPreview() {
    if (session.playback.channelId == hit.id) session.playback.stop();
  }

  if (!available(hit.id)) return;
  final window = WatchGuideWindow(
    LocalSchedule(
      session.database,
      guide,
      session.network,
      session.vault,
      session.origins,
      onlyChannel: hit.id,
      target: hit.kind == SearchKind.programme
          ? (title: hit.title, start: hit.start!, slot: hit.slot!)
          : null,
    ),
    now: now,
  );
  final navigation = ScheduleNavigation();
  final memory = GcBrowseMemory();
  // A replaced or relocked channel must also stop when the live view is
  // behind full-screen controls, or its next schedule read fails.
  final access = source.changes.listen((_) {
    if (active && !transferred && !accessible(hit.id)) stopPreview();
  });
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
            favourite: playbackFavourite,
            transferred: () => transferred,
            handoff: handoff,
            searchAccess: (id, label) => transferred
                ? guideAccess(id, label)
                : label == (hit.channel ?? hit.title) && accessible(id),
            showGroup: showGroup == null
                ? null
                : (overlay, id, playing) async {
                    final moved = await showGroup(
                      overlay,
                      id,
                      () => context.mounted && playing() && accessible(id),
                    );
                    if (moved) {
                      // The player closes its own full-screen layer first. Retire
                      // just the single-result route once the normal guide mounts.
                      transferred = true;
                      GcFrame.afterLayout(close);
                    }
                    return moved;
                  },
            surface: surface,
            openSettings: close,
            channels: (play, video) => GcGuideViewport(
              child: ScheduleBrowser(
                window: window,
                exitToLibrary: close,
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
  } catch (_) {
    stopPreview();
    rethrow;
  } finally {
    // Ordinary Back releases playback. A successful transfer keeps it live.
    active = false;
    window.dispose();
    unawaited(access.cancel());
  }
  if (failure case final error?) throw error;
}
