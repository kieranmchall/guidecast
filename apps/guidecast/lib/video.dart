import 'package:design_system/design_system.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/surface.dart';

import 'guidecast.dart';

/// Retain one binding through preview and full-screen transitions.
final class GuidecastVideo {
  GuidecastVideo(
    GuidecastSession session, {
    GcVideoSurface Function(PlayerEngine) bind = mpvSurface,
  }) : surface = bind(session.player);

  final GcVideoSurface surface;
}
