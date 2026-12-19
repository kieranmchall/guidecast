part of 'navigation.dart';

enum GcPosterFailure { animated, dimensionLimit, pixelLimit, malformed }

GcPosterFailure? _checkDimensions(int width, int height) {
  if (width < posterLimits.minimum || height < posterLimits.minimum)
    return GcPosterFailure.malformed;
  if (width > posterLimits.dimension || height > posterLimits.dimension)
    return GcPosterFailure.dimensionLimit;
  if (width * height > posterLimits.pixels) return GcPosterFailure.pixelLimit;
  return null;
}

/// Inspect only the descriptor, before requesting a frame. The renderer
/// independently enforces the same limits even without this preflight.
extension GcPosterInspection on GcPosterArtwork {
  Future<GcPosterFailure?> inspectSize() async {
    final data = bytes;
    if (data == null || data.isEmpty) return GcPosterFailure.malformed;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(data);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      return _checkDimensions(descriptor.width, descriptor.height);
    } catch (_) {
      return GcPosterFailure.malformed;
    } finally {
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}

/// Do not share cache keys with unguarded images, even for the same buffer.
final class _PosterBytes extends MemoryImage {
  const _PosterBytes(super.bytes);
}

/// Resize only after inspecting the actual intrinsic dimensions. No frame
/// reaches Image until the container passes and the codec is single-frame.
final class _StaticPoster extends ResizeImage {
  _StaticPoster(Uint8List bytes)
    : super(
        _PosterBytes(bytes),
        width: browse.posterPixels,
        height: browse.posterHeightPixels,
        policy: ResizeImagePolicy.fit,
      );

  @override
  ImageStreamCompleter loadImage(
    ResizeImageKey key,
    ImageDecoderCallback decode,
  ) => super.loadImage(key, (buffer, {getTargetSize}) async {
    final codec = await decode(
      buffer,
      getTargetSize: (width, height) {
        final failure = _checkDimensions(width, height);
        if (failure != null) throw failure;
        final size = getTargetSize!(width, height);
        return ui.TargetImageSize(
          width: size.width! < posterLimits.minimum
              ? posterLimits.minimum
              : size.width,
          height: size.height! < posterLimits.minimum
              ? posterLimits.minimum
              : size.height,
        );
      },
    );
    if (codec.frameCount != posterLimits.frames) {
      codec.dispose();
      throw GcPosterFailure.animated;
    }
    return codec;
  });
}
