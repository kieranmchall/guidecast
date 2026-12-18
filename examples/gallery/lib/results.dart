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

void main() => runApp(const GcApp(home: ResultsGallery()));

/// A finite synthetic feed exercises lazy construction and the missing-art
/// fallback. No provider, catalogue or account is needed to run the example.
class _Films implements GcResultFeed, GcPosterLoader {
  _Films(this.first, this.open);
  final FocusNode first;
  final void Function(String) open;
  static const names = [
    'Lake House',
    'Silver Lake',
    'Lake by Night',
    'Under the Lake',
    'Hidden Lake',
    'Lake Road',
    'At the Lake',
    'Lake Days',
    'Lake Station',
    'A Quiet Lake',
    'Lake City',
    'Beyond the Lake',
  ];

  @override
  String get detail => 'Sample movie';
  @override
  get load =>
      (Future<void> released) async => null;
  @override
  int get count => names.length;
  @override
  void Function(int, int) get reveal => (_, _) {};
  @override
  Widget Function(int) get card => (index) {
    final label = names[index];
    return GcPosterCard(
      key: ValueKey(label),
      artworkKey: ValueKey(index),
      label: label,
      poster: this,
      focusNode: label == names.first ? first : null,
      onPressed: () => open(label),
    );
  };
}

class ResultsGallery extends StatefulWidget {
  const ResultsGallery({super.key});
  @override
  State<ResultsGallery> createState() => _ResultsState();
}

class _ResultsState extends State<ResultsGallery> {
  final _first = FocusNode();
  final _memory = GcResultMemory();

  @override
  void initState() {
    super.initState();
    GcFocus.afterLayout(_first);
  }

  @override
  void dispose() {
    _first.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GcPage(
    title: 'Results for “Lake”',
    body: GcResultRow(
      title: 'Movies',
      posters: true,
      memory: _memory,
      feed: _Films(
        _first,
        (label) =>
            GcDetails.open(context, GcStatus(message: 'Selected $label')),
      ),
    ),
  );
}
