import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, Widget, runApp;

void main() => runApp(const GcApp(home: TimelineGallery()));

/// A local schedule with a short programme followed by a gap.
class TimelineGallery extends StatefulWidget {
  const TimelineGallery({super.key});
  @override
  State<TimelineGallery> createState() => _TimelineGalleryState();
}

class _TimelineGalleryState extends State<TimelineGallery> {
  final _grid = FocusNode();
  final _start = DateTime.parse('2026-12-17 18:00');
  final _end = DateTime.parse('2026-12-17 20:00');
  final _now = DateTime.parse('2026-12-17 18:15');
  final _change = DateTime.parse('2026-12-17 18:30');
  bool _first = true;
  void _news() => setState(() => _first = true);
  void _gap() => setState(() => _first = false);
  @override
  void dispose() {
    _grid.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GcPage(
    title: 'TV guide',
    body: GcTimeline(
      focusNode: _grid,
      start: _start,
      end: _end,
      now: _now,
      earlier: _news,
      later: _gap,
      up: null,
      down: null,
      description: _first ? 'Evening news' : 'No listings',
      activate: () => GcConfirmation.ask(
        context,
        title: 'Sample channel',
        message: _first ? 'Evening news' : 'No listings',
        cancel: 'Close',
      ),
      rows: [
        GcTimeRow(
          label: 'Sample channel',
          cells: [
            GcTimeCell(
              from: _start,
              until: _change,
              title: 'Evening news',
              selected: _first,
              choose: _news,
              unscheduled: false,
            ),
            GcTimeCell(
              from: _change,
              until: _end,
              title: 'No listings',
              selected: !_first,
              choose: _gap,
              unscheduled: true,
            ),
          ],
        ),
      ],
    ),
  );
}
