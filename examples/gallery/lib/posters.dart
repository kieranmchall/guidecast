import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, State, StatefulWidget, Widget, runApp;

void main() => runApp(const GcApp(home: PosterGallery()));

/// Sample catalogue. Select a title to change its star from details.
class PosterGallery extends StatefulWidget {
  const PosterGallery({super.key});

  @override
  State<PosterGallery> createState() => _PosterGalleryState();
}

class _PosterGalleryState extends State<PosterGallery> implements GcPosterFeed {
  final _memory = GcBrowseMemory();
  final _saved = {'Blue tide', 'Valley road'};
  var _section = GcSymbol.movies;

  List<String> get _titles => _section == GcSymbol.movies
      ? const ['Blue tide', 'The pier', 'Dawn']
      : const ['Evening walk', 'Valley road', 'Winter skies'];

  @override
  int get count => _titles.length;

  @override
  get poster =>
      (int index, Future<void> released) async => _titles[index] == 'Dawn'
      ? (
          bytes: null,
          explainFailure: ([GcPosterFailure? failure]) =>
              'Poster uses a blocked web port. Contact your provider.\n(AR131)',
          localAddress: (
            reveal: () => 'https://images.example.org:9443/art/Dawn.jpg',
            revoked: const Stream<void>.empty(),
          ),
        )
      : null;

  @override
  get itemAt => (int index) {
    final title = _titles[index];
    final saved = _saved.contains(title);
    return (
      id: title,
      label: title,
      detail: null,
      activate: () => GcDetails.open(
        context,
        GcPanel(
          title: title,
          child: GcFavourite(
            title: title,
            compact: false,
            saved: saved,
            failed: false,
            onPressed: () {
              setState(() => saved ? _saved.remove(title) : _saved.add(title));
              GcTheatre.dismissDetails(context);
            },
          ),
        ),
      ),
    );
  };

  @override
  Widget build(BuildContext context) => GcBrowseShell(
    memory: _memory,
    section: _section,
    items: [
      for (final (label, icon) in [
        ('Movies', GcSymbol.movies),
        ('Series', GcSymbol.series),
      ])
        (
          label: label,
          icon: icon,
          focus: null,
          open: () => setState(() => _section = icon),
        ),
    ],
    child: GcCollection(
      section: _section,
      feed: this,
      isFavourite: _saved.contains,
    ),
  );
}
