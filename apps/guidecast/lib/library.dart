import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        AppLifecycleState,
        WidgetsBinding,
        WidgetsBindingObserver,
        BuildContext,
        FocusNode,
        State,
        StatefulWidget,
        ValueKey,
        Widget;
import 'package:guide_application/guide_application.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_presentation/guide_presentation.dart';
import 'package:library_application/library_application.dart';
import 'package:library_data/library_data.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_presentation/library_presentation.dart';
import 'package:navigation_presentation/navigation_presentation.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_presentation/playback_presentation.dart';

import 'guidecast.dart';
import 'video.dart';

class SignedInLibrary extends StatefulWidget {
  const SignedInLibrary({
    super.key,
    required this.openSession,
    this.now = DateTime.now,
    this.surface,
  });
  final DateTime Function() now;
  final GcVideoSurface? surface;
  final GuidecastSession Function() openSession;
  @override
  State<SignedInLibrary> createState() => _LibraryState();
}

class _LibraryState extends State<SignedInLibrary> with WidgetsBindingObserver {
  GuidecastSession? _session;
  CatalogueBloc? _bloc;
  late GcVideoSurface _surface;
  late Map<Shelf, OrganiseGroups> _groups;
  GuideBloc? _guide;
  ExtraGuideBloc? _extra;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  void _open() {
    try {
      final session = _session = widget.openSession();
      _surface = widget.surface ?? GuidecastVideo(session).surface;
      _groups = {
        for (final shelf in Shelf.values)
          shelf: OrganiseGroups(
            StoredGroups(session.database, switch (shelf) {
              Shelf.live => GroupFamily.live,
              Shelf.movies => GroupFamily.movies,
              Shelf.series => GroupFamily.series,
            }),
          ),
      };
      final repository = XtreamCatalogue(
        session.database,
        session.network,
        session.vault,
        now: widget.now,
      );
      final catalogue = _bloc = CatalogueBloc(
        RefreshCatalogue(ImportCatalogue(repository), now: widget.now),
      );
      _guide = GuideBloc(
        RefreshGuide(
          ProviderGuide(
            session.database,
            session.network,
            session.vault,
            now: widget.now,
          ),
          now: widget.now,
        ),
        catalogue.stream
            .map((state) => state[Shelf.live]?.page)
            .distinct()
            .map(
              (page) => [
                if (page != null)
                  for (final item in page.items) item.id.providerId,
              ],
            ),
      );
      _extra = ExtraGuideBloc(
        ManageExtraGuide(
          ExtraGuide(
            session.database,
            session.network,
            session.vault,
            now: widget.now,
          ),
        ),
        () => _guide?.add(RecalculateListings()),
      );
      catalogue.add(OpenLibrary());
    } catch (_) {
      _session?.close();
      _session = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _session?.playback.stop();
    }
    if (state == AppLifecycleState.resumed) {
      _bloc?.add(ResumeLibrary());
      _guide?.add(CheckGuide());
    } else {
      _guide?.add(PauseGuide());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _extra?.close();
    _guide?.close();
    _bloc?.close();
    // A native vault write may complete after cancellation. Keep both
    // stores open until the repository finishes or restores the old URL.
    final session = _session;
    final pending = _extra?.pending;
    if (pending == null) {
      session?.close();
    } else {
      pending.whenComplete(() => session?.close());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bloc = _bloc;
    if (bloc == null) {
      return GcPage(
        title: 'Open your library',
        body: GcForm(
          children: [
            const GcStatus(
              kind: GcStatusKind.error,
              message:
                  'Cannot open the library. Check access to local storage.',
            ),
            GcButton(
              label: 'Try again',
              autofocus: true,
              onPressed: () => setState(_open),
            ),
          ],
        ),
      );
    }
    Widget groups(Shelf shelf, FocusNode back, Widget child) => LibraryGroups(
      key: ValueKey(shelf),
      groups: _groups[shelf]!,
      back: back,
      select: (id) => bloc.add(SelectGroup(shelf, id)),
      child: child,
    );
    Widget Function(FocusNode) section(Shelf shelf) =>
        (back) => groups(
          shelf,
          back,
          CatalogueList(bloc: bloc, shelf: shelf, back: back),
        );
    return GuidecastNavigation(
      status: LibraryProgress(bloc: bloc),
      extraGuide: ExtraGuideSettings(bloc: _extra!),
      leavePlayback: () {
        final session = _session!.playback;
        if (session.status == LiveStatus.idle) return false;
        session.stop();
        return true;
      },
      account: const GcPanel(
        title: 'Provider account',
        child: GcStatus(
          message: 'One Xtream login is saved on this device. If your login was rejected, check your subscription and connection limit with your provider.',
        ),
      ),
      live: (back, home, settings) => LiveBrowser(
        home: home,
        session: _session!.playback,
        surface: _surface,
        back: back,
        openSettings: settings,
        channels: (play) => groups(
          Shelf.live,
          back,
          GuideListings(
            bloc: _guide!,
            builder: (details, footer) => CatalogueList(
              bloc: bloc,
              shelf: Shelf.live,
              back: back,
              onPlay: play,
              details: details,
              footer: footer,
            ),
          ),
        ),
      ),
      movies: section(Shelf.movies),
      series: section(Shelf.series),
    );
  }
}
