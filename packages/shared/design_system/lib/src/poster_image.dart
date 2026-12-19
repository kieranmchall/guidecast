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

/// Keep the dialog tied to the original artwork, even when focus moves
/// off the card or another route appears above it.
class _PosterDetails {
  _PosterDetails(this.address, this.explanation);
  final ({String? Function() reveal, Stream<void> revoked}) address;
  final String explanation;
  DialogRoute<void>? _active;
  bool _disposed = false;

  Future<void> open(BuildContext context) async {
    if (_active != null || _disposed) return;
    final route = _active = DialogRoute<void>(
      context: context,
      builder: (_) => _SourceDialog(
        explanation: explanation,
        reveal: () => _disposed ? null : address.reveal(),
      ),
    );
    final subscription = address.revoked.listen((_) => _dismiss());
    try {
      await Navigator.of(context, rootNavigator: true).push(route);
    } finally {
      if (_active == route) _active = null;
      await subscription.cancel();
    }
  }

  void _dismiss() {
    final route = _active;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  void dispose() {
    _disposed = true;
    // A card can be replaced during layout, when Navigator is locked.
    GcFrame.afterLayout(_dismiss);
  }
}

class _SourceDialog extends StatefulWidget {
  const _SourceDialog({required this.explanation, required this.reveal});
  final String explanation;
  final String? Function() reveal;

  @override
  State<_SourceDialog> createState() => _SourceDialogState();
}

class _SourceDialogState extends State<_SourceDialog> {
  final _scroll = ScrollController();
  bool _requested = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _move(double step) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    _scroll.jumpTo(
      (position.pixels + step).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final source = _requested ? widget.reveal() : null;
    return Dialog(
      constraints: BoxConstraints(maxWidth: roles.dialogLimit),
      child: Padding(
        padding: EdgeInsets.all(roles.panelInset),
        child: CallbackShortcuts(
          bindings: {
            if (_requested) ...{
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _move(-roles.target),
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _move(roles.target),
            },
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: roles.panelInset,
            children: [
              Text(
                'Poster details',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Flexible(
                child: SingleChildScrollView(
                  controller: _scroll,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: roles.panelInset,
                    children: [
                      Text(widget.explanation),
                      if (!_requested)
                        const Text(
                          'Show the blocked image address on this device. Private parts stay hidden.',
                        )
                      else if (source == null)
                        const Text('Address no longer available.')
                      else ...[
                        if (source.contains('…'))
                          const Text('Some parts are hidden.'),
                        _LocalAddress(source),
                      ],
                    ],
                  ),
                ),
              ),
              GcButton(
                autofocus: true,
                label: _requested ? 'Back' : 'Show URL',
                onPressed: () {
                  if (_requested) {
                    Navigator.of(context).pop();
                  } else {
                    setState(() => _requested = true);
                  }
                },
              ),
              if (!_requested)
                GcButton(
                  label: 'Back',
                  kind: GcButtonKind.secondary,
                  onPressed: () => Navigator.of(context).pop(),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Never put the address in Text, semantics, tooltips or a selectable
/// control. Paint wrapped lines locally without Flutter diagnostic strings.
class _LocalAddress extends StatelessWidget {
  const _LocalAddress(this.source);
  final String source;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final painter = _AddressPainter(
        TextSpan(text: source, style: Theme.of(context).textTheme.bodyLarge),
        MediaQuery.textScalerOf(context),
      );
      return Semantics(
        label: 'Blocked poster URL shown on screen',
        child: CustomPaint(
          size: Size(box.maxWidth, painter.height(box.maxWidth)),
          painter: painter,
        ),
      );
    },
  );
}

class _AddressPainter extends CustomPainter {
  _AddressPainter(this.span, this.scaler);
  final TextSpan span;
  final TextScaler scaler;

  TextPainter _layout(double width) => TextPainter(
    text: span,
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout(maxWidth: width);

  double height(double width) {
    final text = _layout(width);
    final height = text.height;
    text.dispose();
    return height;
  }

  @override
  void paint(Canvas canvas, Size size) {
    _layout(size.width)
      ..paint(canvas, Offset.zero)
      ..dispose();
  }

  @override
  bool shouldRepaint(_AddressPainter oldDelegate) => true;
}
