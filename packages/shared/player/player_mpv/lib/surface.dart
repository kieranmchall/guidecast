import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:player_core/player_core.dart';

import 'src/engine.dart';

final class _Feed implements GcVideoComposer, GcSoftwareVideoFeed {
  _Feed(this.player);
  final PlayerEngine player;
  @override
  bool Function(Uint8List) get valid =>
      (pixels) => validFor(player, pixels);
  @override
  void Function(Uint8List, GcVideoConversion) get complete => (pixels, result) {
    if (result == GcVideoConversion.cancelled) return;
    completeFor(player, pixels, failed: result == GcVideoConversion.failed);
  };
  @override
  void compose(GcPictureShape shape) => composeFor(player, shape.ratio);
  @override
  void Function(double?) get positionCaptions =>
      (bottom) => positionCaptionsFor(player, bottom);
  @override
  Stream<({Uint8List? rgba, int? textureId, int columns, int rows})?>
  get frames => framesFor(player, display: true).map(
    (frame) => frame == null
        ? null
        : (
            rgba: frame.rgba,
            textureId: frame.textureId,
            columns: frame.columns,
            rows: frame.rows,
          ),
  );
}

/// Create once alongside the engine. Moving the surface never opens media.
GcVideoSurface mpvSurface(PlayerEngine player) {
  final feed = _Feed(player);
  return (_) => GcVideoPicture(feed: feed);
}
