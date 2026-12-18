import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        BuildContext,
        FocusNode,
        State,
        StatefulWidget,
        ValueKey,
        Widget,
        runApp;

void main() => runApp(const GcApp(home: ShelfGallery()));

class _SamplePoster implements GcPosterLoader {
  @override
  String get detail => 'Artwork unavailable';
  @override
  get load =>
      (Future<void> released) async => null;
}

/// Display-only samples, independent of account and catalogue packages.
class ShelfGallery extends StatefulWidget {
  const ShelfGallery({super.key});
  @override
  State<ShelfGallery> createState() => _ShelfGalleryState();
}

class _ShelfGalleryState extends State<ShelfGallery> {
  final _menu = FocusNode();
  final _tile = FocusNode();
  final _poster = FocusNode();
  FocusNode? _opener;
  @override
  void dispose() {
    _menu.dispose();
    _tile.dispose();
    _poster.dispose();
    super.dispose();
  }

  void _back() {
    final opener = _opener;
    setState(() => _opener = null);
    if (opener != null) GcFocus.afterLayout(opener);
  }

  @override
  Widget build(BuildContext context) => GcBack(
    onBack: _opener != null ? _back : null,
    child: _opener != null
        ? GcScreenCheck(
            title: 'Display check',
            exitLabel: 'Exit full screen',
            onExit: _back,
          )
        : GcPage(
            title: 'Navigation',
            navigation: GcNavigationBar(
              brand: 'Guidecast',
              items: [
                GcNavigationItem(
                  label: 'Samples',
                  symbol: GcSymbol.home,
                  selected: true,
                  focusNode: _menu,
                  autofocus: true,
                  onPressed: () => _tile.requestFocus(),
                ),
              ],
            ),
            body: GcSectionsList(
              children: [
                GcShelf(
                  title: 'Sample channels',
                  selectedKey: const ValueKey('display'),
                  fallback: _menu,
                  children: [
                    GcTile(
                      key: const ValueKey('display'),
                      label: 'Test pattern',
                      symbol: GcSymbol.live,
                      detail: 'Screen check',
                      focusNode: _tile,
                      onPressed: () => setState(() => _opener = _tile),
                    ),
                  ],
                ),
                GcShelf(
                  title: 'Recently added movies',
                  fallback: _menu,
                  children: [
                    GcPosterCard(
                      key: const ValueKey('sample'),
                      label: 'Test pattern film',
                      poster: _SamplePoster(),
                      artworkKey: const ValueKey('fallback'),
                      focusNode: _poster,
                      onPressed: () => setState(() => _opener = _poster),
                    ),
                  ],
                ),
              ],
            ),
          ),
  );
}
