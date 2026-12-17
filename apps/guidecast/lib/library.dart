import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, Widget;
import 'package:navigation_presentation/navigation_presentation.dart';

import 'guidecast.dart';

class SignedInLibrary extends StatefulWidget {
  const SignedInLibrary({super.key, required this.openSession});
  final GuidecastSession Function() openSession;
  @override
  State<SignedInLibrary> createState() => _LibraryState();
}

class _LibraryState extends State<SignedInLibrary> {
  GuidecastSession? _session;
  CatalogueBloc? _bloc;
  @override
  void initState() {
    super.initState();
    _open();
  }

  void _open() {
    try {
      final session = _session = widget.openSession();
      final repository = XtreamCatalogue(
        session.database,
        session.network,
        session.vault,
      );
      _bloc = CatalogueBloc(ImportCatalogue(repository))..add(OpenLibrary());
    } catch (_) {
      _session?.close();
      _session = null;
    }
  }

  @override
  void dispose() {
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
    Widget Function(FocusNode) section(Shelf shelf) =>
        (back) => CatalogueList(bloc: bloc, shelf: shelf, back: back);
    return GuidecastNavigation(
      status: LibraryProgress(bloc: bloc),
      live: section(Shelf.live),
      movies: section(Shelf.movies),
      series: section(Shelf.series),
    );
  }
}
