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

/// A failed registration leaves local playback available. Keep the
/// registration stage, known cause and stable guidance on the controls.
enum MediaControlStage { link, register }

enum MediaControlProblem implements Exception {
  linkage(
    MediaControlStage.link,
    'MC101',
    'Mac media support failed to load. Use in-app controls and update Guidecast.',
  ),
  unavailable(
    MediaControlStage.register,
    'MC201',
    'Mac media controls unavailable. Use in-app controls or reopen Guidecast.',
  ),
  unknown(
    MediaControlStage.register,
    'MC299',
    'Mac media controls failed to start. Use the in-app controls.',
  );

  const MediaControlProblem(this.stage, this.code, this.guidance);
  final MediaControlStage stage;
  final String code, guidance;
}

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
