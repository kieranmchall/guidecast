import 'dart:math' show max, min;

import 'package:material_ui/material_ui.dart';

/// A single deadline governs entry information and recalled controls.
const playbackInactivity = Duration(seconds: 5);
const playbackPointerInactivity = Duration(seconds: 3);
const seekFeedback = Duration(seconds: 2);
const seekHold = Duration(milliseconds: 500);
const seekRepeat = Duration(milliseconds: 200);
const posterDetailsHold = Duration(milliseconds: 500);
const guideBackHold = Duration(milliseconds: 500);
const guideBackRepeat = Duration(milliseconds: 200);
const _informationLines = 2;
const _none = 0.0;
const _unit = 4.0;
const _small = 8.0;
const _medium = 12.0;
const _regular = 16.0;
const _large = 24.0;
const _section = 32.0;
const _wide = 48.0;
const _jumbo = 64.0;
const _minimumColumns = 1;
const _maximumColumns = 3;
const _tileWidth = 232.0;
const _programmeGaps = 3;
const _artExtent = 108.0;
const _transportOpacity = 0.76;
const _artOpacity = 0.24;
const _outline = 2.0;
const _dialogLimit = 480.0;
const _guidePreviewShare = 0.375;
const _compactPreviewShare = 0.32;
const _compactPreviewLimit = 240.0;
const _compactGroupShare = 0.20;
const _posterWidth = 156.0;
const _compactPosterWidth = 116.0;
const _largeTvHeight = 640.0;
const _widescreen = 16 / 10;
const _guideMaxRows = 64;
const _summaryLines = 3;
const _wideLayout = 800.0;
const _baseFont = 16.0;
const _previewShare = 0.8;
const _timeDivisions = 4;
const _compactDivisions = 2;
const _logoPixels = 64;
const _labelFraction = 0.29;
const _zero = '0';
const _videoRatio = 16 / 9;
const _classicRatio = 4 / 3;
const _cinemaRatio = 2.39;

final scheme = ColorScheme.fromSeed(
  seedColor: Colors.teal,
  brightness: Brightness.dark,
);

/// Material supplies typography and colour roles. Only this layer translates
/// platform metrics into layout choices.
class Roles extends ThemeExtension<Roles> {
  const Roles({required this.tv, this.panelInset = _regular});

  // A TV can present the same short logical canvas at very different
  // output resolutions. Use logical height and honour the viewer's text scale.
  factory Roles.forViewport(BuildContext context, {required bool tv}) {
    if (!tv) return const Roles(tv: false);
    final size = MediaQuery.sizeOf(context);
    if (size.aspectRatio < _widescreen || size.height >= _largeTvHeight) {
      return const Roles(tv: true);
    }
    // Give enlarged captions more room, up to the regular TV card width.
    final scale = MediaQuery.textScalerOf(context).scale(_baseFont) / _baseFont;
    return _CompactTvRoles(
      posterWidth: (_compactPosterWidth * scale).clamp(
        _compactPosterWidth,
        _posterWidth,
      ),
    );
  }

  double get browseInset => panelInset;
  double get railWidth => browse.rail;
  double get groupShare => browse.groupShare;
  double get posterWidth => _posterWidth;
  TextStyle? pageTitle(TextTheme text) => text.headlineLarge;
  TextStyle? sectionTitle(TextTheme text) => text.titleLarge;
  TextStyle? navigationTitle(TextTheme text) => text.headlineSmall;

  final bool tv;
  final double panelInset;
  double get artExtent => _artExtent;
  int get channelDetailLines => _minimumColumns;

  double resultHeight(
    BuildContext context, {
    required bool programmes,
    bool channelPreview = false,
  }) {
    final text = Theme.of(context).textTheme;
    double line(TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: 'A', style: style),
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: Directionality.of(context),
      );
      final height = painter.preferredLineHeight.ceilToDouble();
      painter.dispose();
      return height;
    }

    final padding = EdgeInsets.all(panelInset).vertical;
    if (programmes) {
      return padding +
          brandExtent +
          sectionGap +
          metadataGap * _programmeGaps +
          line(text.headlineSmall) * browse.labelLines +
          line(text.bodyLarge) * browse.labelLines;
    }
    // Allow a wrapped channel name or one line each of name and metadata.
    // Measure both styles independently for non-linear accessibility scales.
    final name = line(text.titleMedium);
    // Preview keeps its action below up to two lines of channel name.
    final summary =
        (channelPreview ? name * informationLines : name) +
        metadataGap +
        line(text.bodyMedium);
    return padding + max(symbolExtent, max(name * informationLines, summary));
  }

  double get brandExtent => _section;
  double get symbolExtent => _large;
  double get timelineBadge => _regular;
  double get artOpacity => _artOpacity;
  double shelfWidth(
    BuildContext context,
    double available, {
    bool channelPreview = false,
  }) {
    final minimum =
        _tileWidth *
        MediaQuery.textScalerOf(context).scale(_baseFont) /
        _baseFont;
    // Keep favourites the same width in a short wrap and a scrolling row.
    if (channelPreview) return minimum.clamp(_none, available);
    final columns = ((available + cardGap) / (minimum + cardGap)).floor().clamp(
      _minimumColumns,
      _maximumColumns,
    );
    return (available + cardGap) / columns - cardGap;
  }

  double guidePreviewWidth(double width) => width * _guidePreviewShare;
  int get summaryLines => _summaryLines;
  int guideRows(BuildContext context, BoxConstraints box) {
    final header =
        guidePreviewWidth(box.maxWidth) / videoRatio + controlGap + target;
    return ((box.maxHeight - header) / timelineRow(context)).floor().clamp(
      _minimumColumns,
      _guideMaxRows,
    );
  }

  int get clockDigits => _compactDivisions;
  String get clockZero => _zero;
  int get informationLines => _informationLines;
  int get timelineLines => _compactDivisions;
  int get timelineSingleLine => _minimumColumns;
  int get logoPixels => _logoPixels;
  int timelineTicks(bool narrow) => narrow ? _compactDivisions : _timeDivisions;
  double timelineLabel(double available, bool narrow) =>
      narrow ? available * _labelFraction : _tileWidth;
  double timelineRow(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(target + controlGap);
  double get timelineInset => _unit;
  double get dialogLimit => _dialogLimit;
  double get pageMargin => tv ? _wide : _large;
  EdgeInsets get contentInsets => pageInsets;
  double get target => tv ? _jumbo : _wide;

  // Fit short rails in grid steps. Tighten the gaps before scrolling,
  // but keep at least a desktop-sized hit target for every action.
  ({double height, double gap}) railButtons(double height, int count) {
    if (count <= browse.step) return (height: target, gap: controlGap);
    final gaps = count - browse.step;
    final gap = height < count * _wide + gaps * controlGap ? _unit : controlGap;
    final units = ((height - gap * gaps) / count / _unit).floor();
    return (height: (units * _unit).clamp(_wide, target), gap: gap);
  }

  double get sectionGap => _section;
  double get controlGap => _small;
  double get cardGap => _regular;
  double get iconGap => _small;
  double get metadataGap => _unit;
  double get outline => _outline;
  double get ringInset => _unit;
  double previewLimit(double viewport) => viewport * _previewShare;
  double get videoRatio => _videoRatio;
  static const wideRatio = _videoRatio;
  static const classicRatio = _classicRatio;
  static const cinemaRatio = _cinemaRatio;
  Radius get corner => const Radius.circular(_medium);
  Color get focus => scheme.primary;
  Color get selected => scheme.secondaryContainer;
  Color get scrim => scheme.scrim;
  double get transportOpacity => _transportOpacity;
  double get seekTrack => tv ? _small : _unit;
  double get playheadRadius => tv ? _medium : _small;
  Color get seekRemaining => scheme.outline;
  Color get seekElapsed => scheme.primary;
  Color get playhead => scheme.onSurface;
  Color get seekTarget => scheme.tertiary;
  TextStyle? seekLabel(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return tv ? text.headlineSmall : text.titleMedium;
  }

  Color get muted => scheme.onSurfaceVariant;

  static Roles of(BuildContext context) =>
      Theme.of(context).extension<Roles>()!;

  bool stackSections(BuildContext context, double width) =>
      width <
      _wideLayout *
          MediaQuery.textScalerOf(context).scale(_baseFont) /
          _baseFont;

  EdgeInsets get pageInsets => EdgeInsets.all(pageMargin);

  Duration motion(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : kThemeAnimationDuration;

  @override
  Roles copyWith({double? panelInset}) =>
      Roles(tv: tv, panelInset: panelInset ?? this.panelInset);

  @override
  Roles lerp(Roles? other, double t) => other ?? this;

  ThemeData theme() {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(corner),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      extensions: [this],
      visualDensity: VisualDensity.standard,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: Size(_none, target),
          shape: shape,
        ),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: scheme.surfaceContainerHigh,
        border: UnderlineInputBorder(borderRadius: BorderRadius.all(corner)),
        constraints: BoxConstraints(minHeight: target),
      ),
    );
  }
}

class _CompactTvRoles extends Roles {
  const _CompactTvRoles({required this.posterWidth, super.panelInset})
    : super(tv: true);

  @override
  final double posterWidth;

  @override
  double get browseInset => _medium;
  @override
  double get railWidth => _jumbo;
  @override
  double get groupShare => _compactGroupShare;
  @override
  double guidePreviewWidth(double width) =>
      min(width * _compactPreviewShare, _compactPreviewLimit);
  @override
  EdgeInsets get contentInsets => const EdgeInsets.all(_large);
  @override
  double get target => _wide;
  @override
  double get sectionGap => _medium;
  @override
  double get cardGap => _medium;

  @override
  TextStyle? pageTitle(TextTheme text) => text.titleLarge;
  @override
  TextStyle? sectionTitle(TextTheme text) => text.titleMedium;
  @override
  TextStyle? navigationTitle(TextTheme text) => text.titleLarge;

  @override
  Roles copyWith({double? panelInset}) => _CompactTvRoles(
    posterWidth: posterWidth,
    panelInset: panelInset ?? this.panelInset,
  );
}

// Intrinsic image bounds, checked before decoding the first frame.
const posterLimits = (dimension: 4096, pixels: 8000000, frames: 1, minimum: 1);

// Shared proportions for the browsing rail and the two independent panes.
const browse = (
  rail: 76.0,
  minViewport: 720.0,
  groupWidth: 264.0,
  groupMin: 160.0,
  groupShare: .235,
  groupRows: 32,
  groupEndAnchor: 1.0,
  choiceRows: 4,
  posterRatio: 2 / 3,
  posterCaption: 96.0,
  posterPixels: 320,
  posterHeightPixels: 480,
  maxPosters: 8,
  minPosters: 2,
  cache: 4,
  first: 0,
  step: 1,
  labelLines: 2,
);
final cinema = (
  background: scheme.surface,
  nav: scheme.surfaceContainer,
  groups: scheme.surfaceContainerHigh,
  active: scheme.secondaryContainer,
  accent: scheme.primary,
  muted: scheme.onSurfaceVariant,
  highlight: scheme.onSurface,
);
