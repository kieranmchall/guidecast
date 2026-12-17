import 'package:material_ui/material_ui.dart';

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
const _artExtent = 108.0;
const _artOpacity = 0.24;
const _outline = 2.0;
const _dialogLimit = 480.0;
const _wideLayout = 800.0;
const _baseFont = 16.0;
const _previewShare = 0.8;
const _videoRatio = 16 / 9;

final scheme = ColorScheme.fromSeed(
  seedColor: Colors.teal,
  brightness: Brightness.dark,
);

/// Material supplies typography and colour roles. Only this layer translates
/// platform metrics into layout choices.
class Roles extends ThemeExtension<Roles> {
  const Roles({required this.tv, this.panelInset = _regular});

  final bool tv;
  final double panelInset;
  double get artExtent => _artExtent;
  double get brandExtent => _section;
  double get symbolExtent => _large;
  double get artOpacity => _artOpacity;
  double shelfWidth(BuildContext context, double available) {
    final minimum =
        _tileWidth *
        MediaQuery.textScalerOf(context).scale(_baseFont) /
        _baseFont;
    final columns = ((available + cardGap) / (minimum + cardGap)).floor().clamp(
      _minimumColumns,
      _maximumColumns,
    );
    return (available + cardGap) / columns - cardGap;
  }

  double get dialogLimit => _dialogLimit;
  double get pageMargin => tv ? _wide : _large;
  double get target => tv ? _jumbo : _wide;
  double get sectionGap => _section;
  double get controlGap => _small;
  double get cardGap => _regular;
  double get iconGap => _small;
  double get metadataGap => _unit;
  double get outline => _outline;
  double get ringInset => _unit;
  double previewLimit(double viewport) => viewport * _previewShare;
  double get videoRatio => _videoRatio;
  Radius get corner => const Radius.circular(_medium);
  Color get focus => scheme.primary;
  Color get selected => scheme.secondaryContainer;
  Color get scrim => scheme.scrim;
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

/// Shared metrics for the guide, group sidebar and on-demand grids.
const browse = (
  rail: 68.0,
  narrowRail: 52.0,
  compact: 940.0,
  groupWidth: 264.0,
  groupMin: 160.0,
  groupShare: .235,
  channelShare: .31,
  channelLimit: 260.0,
  posterWidth: 174.0,
  posterRatio: 2 / 3,
  posterCaption: 54.0,
  timeScale: Duration(minutes: 30),
  ticks: 3,
  window: Duration(minutes: 90),
  heroLimit: 236.0,
  heroShare: .31,
  row: 58.0,
  groupRows: 48,
  cache: 5,
  separator: 1.0,
  line: 2.0,
  artSize: 384,
  labels: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'],

  first: 0,
  step: 1,
  clockDigits: 2,
  coverLines: 4,
  singleLine: 1,
  labelLines: 2,
  maxPosters: 12,
  empty: 0.0,
  full: 1.0,
  pictureShare: .47,
  logoScale: 2,
);

final _night = ColorScheme.fromSeed(
  seedColor: Colors.blue,
  brightness: Brightness.dark,
);
final cinema = (
  background: _night.surface,
  nav: _night.surfaceContainer,
  groups: _night.surfaceContainerHigh,
  active: _night.secondaryContainer,
  accent: _night.primary,
  muted: _night.onSurfaceVariant,
  rule: _night.outlineVariant,
  cell: _night.surfaceContainerLow,
  highlight: _night.onSurface,
  screen: Colors.black,
  clear: Colors.transparent,
  tones: [
    Colors.blueGrey.shade700,
    Colors.deepPurple.shade800,
    Colors.teal.shade900,
    Colors.pink.shade900,
    Colors.indigo.shade700,
  ],
);
