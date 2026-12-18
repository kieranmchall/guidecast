import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, State, StatefulWidget, ValueKey, Widget, runApp;

void main() => runApp(const GcApp(home: ChannelCardGallery()));

/// Local samples for comparing a wrapped name with a single name or a
/// separate programme line at the current text scale.
class ChannelCardGallery extends StatefulWidget {
  const ChannelCardGallery({super.key});

  @override
  State<ChannelCardGallery> createState() => _ChannelCardGalleryState();
}

class _ChannelCardGalleryState extends State<ChannelCardGallery>
    implements GcResultFeed {
  final _position = GcResultMemory();
  static const _stations = [
    ('Beacon', null),
    ('Coast and countryside regional news', null),
    ('Archive', 'The sea in spring'),
    ('Evening concerts', 'Music from the summer festival'),
    ('Planet', null),
  ];
  String? _selected;

  @override
  int get count => _stations.length;

  @override
  void Function(int, int) get reveal => (_, _) {};

  @override
  Widget? Function(int) get card => (index) {
    final (name, programme) = _stations[index];
    return GcChannelCard(
      key: ValueKey(name),
      label: name,
      detail: programme,
      onPressed: () => setState(() => _selected = name),
    );
  };

  @override
  Widget build(BuildContext context) => GcPage(
    title: 'Search',
    body: GcSectionsList(
      children: [
        GcResultRow(title: 'Channels', memory: _position, feed: this),
        if (_selected case final name?) GcStatus(message: 'Selected $name'),
      ],
    ),
  );
}
