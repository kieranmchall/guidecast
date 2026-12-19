import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, State, StatefulWidget, Widget, runApp;

void main() => runApp(const GcApp(home: PlaybackGallery()));

/// Local timestamps for a two-hour screening. The gallery acknowledges
/// each seek immediately so it needs neither a player nor a media source.
class PlaybackGallery extends StatefulWidget {
  const PlaybackGallery({super.key});

  @override
  State<PlaybackGallery> createState() => _PlaybackGalleryState();
}

class _PlaybackGalleryState extends State<PlaybackGallery> {
  static final _start = DateTime.parse('2026-12-17 18:00Z');
  static Duration _elapsed(String time) =>
      DateTime.parse('2026-12-17 ${time}Z').difference(_start);

  var _position = _elapsed('18:42:15');
  var _paused = false;

  @override
  Widget build(BuildContext context) => GcVideoSlot(
    surface: (_) => GcVideoPicture.placeholder('Synthetic film'),
    fullScreen: true,
    controlFocus: true,
    label: 'Playback controls',
    onPressed: () {},
    controls: GcTransportBar(
      timeline: GcSeekBar(
        position: _position,
        total: _elapsed('20:00'),
        step: _elapsed('18:00:10'),
        onSeek: (target) => setState(() => _position = target),
      ),
      actions: [
        GcButton(
          label: _paused ? 'Resume' : 'Pause',
          autofocus: true,
          onPressed: () => setState(() => _paused = !_paused),
        ),
      ],
    ),
  );
}
