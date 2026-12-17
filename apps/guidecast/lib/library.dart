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

import 'guidecast.dart';

class SignedInLibrary extends StatefulWidget {
  const SignedInLibrary({
    super.key,
    required this.openSession,
    this.now = DateTime.now,
    this.onTune,
  });
  final DateTime Function() now;
  final void Function(String id, String label)? onTune;
  final GuidecastSession Function() openSession;
  @override
  State<SignedInLibrary> createState() => _LibraryState();
}

class _LibraryState extends State<SignedInLibrary> with WidgetsBindingObserver {
  GuidecastSession? _session;
  CatalogueBloc? _bloc;
  late Map<Shelf, OrganiseGroups> _groups;
  GuideBloc? _guide;
  WatchGuideWindow? _window;
  final _navigation = ScheduleNavigation();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  void _open() {
    try {
      final session = _session = widget.openSession();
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
      final guide = ProviderGuide(
        session.database,
        session.network,
        session.vault,
        now: widget.now,
      );
      _window = WatchGuideWindow(
        LocalSchedule(
          session.database,
          guide,
          session.network,
          session.vault,
          session.origins,
        ),
        now: widget.now,
      );
      _guide = GuideBloc(
        RefreshGuide(guide, now: widget.now),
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
      catalogue.add(OpenLibrary());
    } catch (_) {
      _session?.close();
      _session = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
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
    _window?.dispose();
    _guide?.close();
    _bloc?.close();
    _session?.close();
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
      select: (id) {
        if (shelf == Shelf.live) _window?.selectGroup(id);
        bloc.add(SelectGroup(shelf, id));
      },
      child: child,
    );
    void tune(String id, String label) {
      final play = widget.onTune;
      if (play == null) {
        CatalogueList.showOffline(context, label);
      } else {
        play(id, label);
      }
    }

    Widget Function(FocusNode) section(Shelf shelf) =>
        (back) => groups(
          shelf,
          back,
          CatalogueList(bloc: bloc, shelf: shelf, back: back),
        );
    return GuidecastNavigation(
      status: LibraryProgress(bloc: bloc),
      leaveGuide: _navigation.back,
      live: (back) => groups(
        Shelf.live,
        back,
        ScheduleBrowser(
          navigation: _navigation,
          window: _window!,
          onTune: tune,
          list: GuideListings(
            bloc: _guide!,
            builder: (details, footer) => CatalogueList(
              bloc: bloc,
              shelf: Shelf.live,
              back: back,
              onSelect: tune,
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
