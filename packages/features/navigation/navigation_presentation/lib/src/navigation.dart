import 'dart:async';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, Widget, ValueKey;
import 'package:flutter_bloc/flutter_bloc.dart';

import 'routes.dart';

extension on Section {
  String get label => switch (this) {
    Section.home => 'Home',
    Section.live => 'Live TV',
    Section.movies => 'Movies',
    Section.series => 'Series',
    Section.search => 'Search',
    Section.settings => 'Settings',
  };

  GcSymbol get symbol => switch (this) {
    Section.home => GcSymbol.home,
    Section.live => GcSymbol.live,
    Section.movies => GcSymbol.movies,
    Section.series => GcSymbol.series,
    Section.search => GcSymbol.search,
    Section.settings => GcSymbol.settings,
  };
}

class GuidecastNavigation extends StatefulWidget {
  const GuidecastNavigation({
    super.key,
    this.status,
    this.home,
    this.leaveGuide,
    this.extraGuide,
    this.protection,
    this.challenge,
    this.live,
    this.movies,
    this.series,
    this.search,
  });
  final Widget? status;
  final Widget Function(FocusNode fallback, Widget shortcuts)? home;
  final bool Function()? leaveGuide;
  final Widget? extraGuide, protection, challenge;
  final Widget Function(FocusNode, void Function())? live;
  final Widget Function(FocusNode)? movies, series;
  final Widget Function(FocusNode, void Function())? search;
  @override
  State<GuidecastNavigation> createState() => _NavigationState();
}

class _NavigationState extends State<GuidecastNavigation> {
  final _bloc = NavigationBloc();
  final _memories = {for (final s in Section.values) s: GcBrowseMemory()};
  Widget Function(FocusNode)? _browser(Section s) => switch (s) {
    Section.live =>
      widget.live == null ? null : (back) => widget.live!(back, _openAccount),
    Section.movies => widget.movies,
    Section.series => widget.series,
    _ => null,
  };
  final _focus = {for (final target in Anchor.values) target: FocusNode()};
  late final StreamSubscription<Anchor> _requests;
  @override
  void initState() {
    super.initState();
    _requests = _bloc.requests.listen((anchor) {
      final section = _bloc.state.section;
      if (anchor == Anchor.back && _browser(section) != null) {
        _memories[section]!.restore(_focus[anchor]!);
      } else {
        GcFocus.afterLayout(_focus[anchor]!);
      }
    });
  }

  @override
  void dispose() {
    _requests.cancel();
    _bloc.close();
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(GuidecastNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.challenge != null && widget.challenge == null) {
      GcFocus.afterLayout(_focus[Anchor.back]!);
    }
  }

  bool _showAccount = false;
  void _openAccount() {
    if (!mounted) return;
    _showAccount = true;
    _bloc.add(const OpenSection(Section.settings));
  }

  void _back() {
    if (_bloc.state.section == Section.live &&
        widget.leaveGuide?.call() == true)
      return;
    if (_memories[_bloc.state.section]!.back()) return;
    _bloc.add(const NavigationAction(ActionKind.back));
  }

  void _check() => _bloc.add(const NavigationAction(ActionKind.checkDisplay));

  @override
  Widget build(BuildContext context) =>
      widget.challenge ??
      BlocBuilder<NavigationBloc, NavigationState>(
        bloc: _bloc,
        builder: (_, state) => GcBack(
          onBack: state.atRoot ? null : _back,
          child: state.fullScreen
              ? GcScreenCheck(
                  title: 'Display check',
                  exitLabel: 'Exit full screen',
                  onExit: _back,
                )
              : _browser(state.section) != null
              ? GcBrowseShell(
                  key: ValueKey(state.section),
                  section: state.section.symbol,
                  memory: _memories[state.section]!,
                  items: [
                    for (final s in Section.values)
                      (
                        label: s.label,
                        icon: s.symbol,
                        open: () => _bloc.add(OpenSection(s)),
                        focus: s == Section.home ? _focus[Anchor.home] : null,
                      ),
                  ],
                  child: _browser(state.section)!(_focus[Anchor.back]!),
                )
              : GcPage(
                  navigation: GcNavigationBar(
                    brand: 'Guidecast',
                    items: [
                      for (final section in Section.values)
                        GcNavigationItem(
                          label: section.label,
                          symbol: section.symbol,
                          selected: state.section == section,
                          autofocus: section == Section.home && state.atRoot,
                          focusNode: section == Section.home
                              ? _focus[Anchor.home]
                              : null,
                          onPressed: () => _bloc.add(OpenSection(section)),
                        ),
                    ],
                  ),
                  title: state.atRoot ? 'Explore' : state.section.label,
                  description: state.hints
                      ? 'Move with arrows or the D-pad. Choose with Enter or OK. Press Escape or Back to return.'
                      : null,
                  body: switch (state.section) {
                    Section.home =>
                      widget.home?.call(_focus[Anchor.home]!, _home()) ??
                          _home(),
                    Section.settings => _settings(state),
                    Section.live => _status('No channels in your library yet.'),
                    Section.movies => _status('No movies in your library yet.'),
                    Section.series => _status('No series in your library yet.'),
                    Section.search =>
                      widget.search?.call(_focus[Anchor.back]!, _back) ??
                          _status('Search isn’t available yet.'),
                  },
                ),
        ),
      );

  Widget _shortcut(
    Section target,
    Anchor anchor,
    String label, {
    String? detail,
  }) => GcTile(
    key: ValueKey(anchor),
    focusNode: _focus[anchor],
    label: label,
    detail: detail,
    symbol: target.symbol,
    onPressed: () => _bloc.add(OpenSection(target, origin: anchor)),
  );

  Widget _home() => GcSectionsList(
    children: [
      if (widget.status case final status?) status,
      GcShelf(
        title: 'Watch',
        fallback: _focus[Anchor.home]!,
        children: [
          _shortcut(
            Section.live,
            Anchor.live,
            'Live TV',
            detail: 'Channels and TV guide',
          ),
          _shortcut(
            Section.movies,
            Anchor.movies,
            'Movies',
            detail: 'Films on demand',
          ),
          _shortcut(
            Section.series,
            Anchor.series,
            'Series',
            detail: 'Seasons and episodes',
          ),
        ],
      ),
      GcShelf(
        title: 'Quick access',
        fallback: _focus[Anchor.home]!,
        children: [
          _shortcut(Section.search, Anchor.search, 'Find a title'),
          GcTile(
            key: const ValueKey(Anchor.display),
            label: 'Check full screen',
            symbol: GcSymbol.display,
            focusNode: _focus[Anchor.display],
            onPressed: _check,
          ),
          _shortcut(Section.settings, Anchor.settings, 'Preferences'),
        ],
      ),
    ],
  );

  Widget _return() => GcButton(
    label: 'Back to Home',
    focusNode: _focus[Anchor.back],
    onPressed: _back,
  );

  Widget _status(String message) => GcForm(
    children: [
      GcStatus(message: message),
      _return(),
    ],
  );

  Widget _settings(NavigationState state) => GcPanel(
    title: 'Navigation for this session',
    child: GcForm(
      menu: true,
      children: [
        GcButton(
          label: state.hints ? 'Control hints on' : 'Control hints off',
          selected: state.hints,
          kind: GcButtonKind.secondary,
          focusNode: _focus[Anchor.hints],
          onPressed: () =>
              _bloc.add(const NavigationAction(ActionKind.toggleHints)),
        ),
        GcButton(
          label: 'Check full screen',
          kind: GcButtonKind.secondary,
          focusNode: _focus[Anchor.settingsDisplay],
          onPressed: _check,
        ),
        GcButton(
          label: 'Reset navigation',
          focusNode: _focus[Anchor.reset],
          kind: GcButtonKind.secondary,
          onPressed: _confirmReset,
        ),
        if (_showAccount)
          const GcPanel(
            title: 'Provider account',
            child: GcStatus(
              message: 'One login is saved on this device. Check your subscription and connection limit with your provider.',
            ),
          ),
        if (widget.extraGuide case final extra?) extra,
        if (widget.protection case final settings?) settings,
        _return(),
      ],
    ),
  );

  Future<void> _confirmReset() async {
    final reset = await GcConfirmation.ask(
      context,
      title: 'Reset navigation?',
      message: 'Turn off control hints for this session. Your account and library stay unchanged.',
      cancel: 'Cancel',
      confirm: 'Reset',
    );
    if (mounted && reset) _bloc.add(const NavigationAction(ActionKind.reset));
  }
}
