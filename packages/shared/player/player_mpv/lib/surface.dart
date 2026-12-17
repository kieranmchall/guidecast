import 'package:design_system/design_system.dart';
import 'package:player_core/player_core.dart';

import 'src/engine.dart';

final class _Feed implements GcVideoFeed {
  _Feed(this.player);
  final PlayerEngine player;
  @override
  Stream<Frame?> get frames => framesFor(player);
}

/// Create once alongside the engine. Moving the surface never opens media.
GcVideoSurface mpvSurface(PlayerEngine player) {
  final feed = _Feed(player);
  return (_) => GcVideoPicture(feed: feed);
}
