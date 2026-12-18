import 'dart:ui' show FramePhase, KeyData, KeyEventType;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'navigation.dart';
import 'video.dart';

/// Explicit opt-in release benchmark for the design system. Only instantiated
/// by the test entrypoint, never by the product. Does not expose pixel data.
final class GcReleaseProbe {
  final _app = WidgetsFlutterBinding.ensureInitialized();
  final _clock = Stopwatch()..start();
  final rasters = <int, int>{};
  final frames = <int>[];
  bool watching = false;
  final _homeFrames = <int>[];
  int? get homeFrame => _homeFrames.where(rasters.containsKey).firstOrNull;
  int get frameNumber => _app.platformDispatcher.frameData.frameNumber;
  Future<void> get endOfFrame => _app.endOfFrame;

  void attach(VoidCallback onError) {
    FlutterError.onError = (_) => onError();
    _app.addTimingsCallback((timings) {
      for (final frame in timings) {
        rasters[frame.frameNumber] = frame.timestampInMicroseconds(
          FramePhase.rasterFinishWallTime,
        );
      }
    });

    _app.addPersistentFrameCallback((_) {
      if (homeFrame != null || _app.rootElement == null) return;
      final focus = FocusManager.instance.primaryFocus;
      final frame = _app.platformDispatcher.frameData.frameNumber;
      if (focus != null &&
          focus is! FocusScopeNode &&
          focus.context != null &&
          find<GcTile>().isNotEmpty)
        _homeFrames.add(frame);
    });
    Object? previous;
    Element? preview;

    // Observe the mounted preview after paint. Only frames that later have
    // raster timings count, even when mpv is still decoding off screen.
    void inspect(Element e) {
      if (e.widget is GcVideoPicture) preview = e;
      if (e.widget case RawImage(:final image)
          when image != null && !identical(image, previous)) {
        previous = image;
        frames.add(_app.platformDispatcher.frameData.frameNumber);
      }
      e.visitChildren(inspect);
    }

    void locate(Element e) {
      if (e.widget is GcVideoPicture) {
        inspect(e);
      } else {
        e.visitChildren(locate);
      }
    }

    _app.addPersistentFrameCallback((_) {
      if (!watching) return;
      final active = preview;
      if (active != null && active.mounted) {
        inspect(active);
      } else {
        locate(_app.rootElement!);
      }
    });
  }

  void left() =>
      _tap(LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft);
  void right() =>
      _tap(LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight);
  void down() =>
      _tap(LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown);

  List<T> find<T extends Widget>() {
    final result = <T>[];
    void visit(Element e) {
      if (e.widget is T) result.add(e.widget as T);
      e.visitChildren(visit);
    }

    visit(_app.rootElement!);
    return result;
  }

  void _tap(LogicalKeyboardKey key, PhysicalKeyboardKey physical) {
    for (final type in [KeyEventType.down, KeyEventType.up]) {
      _app.platformDispatcher.onKeyData!(
        KeyData(
          timeStamp: _clock.elapsed,
          type: type,
          physical: physical.usbHidUsage,
          logical: key.keyId,
          character: null,
          synthesized: true,
        ),
      );
    }
  }
}
