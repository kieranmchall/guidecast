part of 'playback_presentation.dart';

/// The platform sees only commands and availability. No media identity,
/// duration, artwork, progress or access decision leaves the playback route.
typedef MediaCommands = ({
  void Function(bool? paused) playback,
  void Function(bool forward) skip,
  void Function(bool forward, bool pressed) seek,
});
typedef MediaControls = ({
  void Function(bool paused, bool seekable) update,
  void Function() close,
});
typedef MediaControlsFactory = MediaControls? Function(MediaCommands commands);

/// Host-supplied adapter. Its absence leaves in-app media keys fully usable.
class PlaybackMediaScope extends StatelessWidget {
  const PlaybackMediaScope({
    super.key,
    required this.connect,
    required this.child,
  });
  final MediaControlsFactory connect;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
