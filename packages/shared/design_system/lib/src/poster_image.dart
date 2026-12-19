part of 'navigation.dart';

enum GcPosterFailure { animated, oversized, malformed }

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
        if (width < posterLimits.minimum || height < posterLimits.minimum)
          throw GcPosterFailure.malformed;
        if (width > posterLimits.dimension ||
            height > posterLimits.dimension ||
            width * height > posterLimits.pixels) {
          throw GcPosterFailure.oversized;
        }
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
