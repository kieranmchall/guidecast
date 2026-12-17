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

/// Display-only samples, independent of account and catalogue packages.
class ShelfGallery extends StatefulWidget {
  const ShelfGallery({super.key});
  @override
  State<ShelfGallery> createState() => _ShelfGalleryState();
}

class _ShelfGalleryState extends State<ShelfGallery> {
  final _menu = FocusNode();
  final _tile = FocusNode();
  bool _checking = false;
  @override
  void dispose() {
    _menu.dispose();
    _tile.dispose();
    super.dispose();
  }

  void _back() {
    setState(() => _checking = false);
    GcFocus.afterLayout(_tile);
  }

  @override
  Widget build(BuildContext context) => GcBack(
    onBack: _checking ? _back : null,
    child: _checking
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
                      onPressed: () => setState(() => _checking = true),
                    ),
                  ],
                ),
              ],
            ),
          ),
  );
}
