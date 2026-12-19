import 'package:playback_presentation/playback_presentation.dart';
import 'package:player_mpv/media_controls.dart' as platform;

/// A platform without media controls has no registration to diagnose.
MediaControls? connectMediaControls(
  MediaCommands commands, {
  MediaControlsFactory register = platform.connectMediaControls,
}) {
  try {
    return register(commands);
  } on platform.MediaRegistrationFailure catch (failure) {
    throw switch (failure) {
      platform.MediaRegistrationFailure.linkage => MediaControlProblem.linkage,
      platform.MediaRegistrationFailure.unavailable =>
        MediaControlProblem.unavailable,
      platform.MediaRegistrationFailure.unknown => MediaControlProblem.unknown,
    };
  } catch (_) {
    throw MediaControlProblem.unknown;
  }
}
