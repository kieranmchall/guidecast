import 'dart:async';

import 'package:bloc/bloc.dart';

enum Section { home, live, movies, series, search, settings }

enum Anchor {
  home,
  live,
  movies,
  series,
  search,
  settings,
  display,
  hints,
  reset,
  settingsDisplay,
  manageGroups,
  back,
}

sealed class NavigationIntent {
  const NavigationIntent();
}

final class OpenSection extends NavigationIntent {
  const OpenSection(this.target, {this.origin = Anchor.home});
  final Section target;
  final Anchor origin;
}

enum GroupLibrary {
  live(Anchor.live),
  movies(Anchor.movies),
  series(Anchor.series);

  const GroupLibrary(this.anchor);
  final Anchor anchor;
}

/// No library means the chooser. Each editor is a child of that chooser.
final class OpenGroups extends NavigationIntent {
  const OpenGroups([this.library]);
  final GroupLibrary? library;
}

enum ActionKind { back, checkDisplay, toggleHints, reset }

final class NavigationAction extends NavigationIntent {
  const NavigationAction(this.kind);
  final ActionKind kind;
}

/// A single section and one optional overlay. Platform dialogs have their
/// own modal route and consume Back before it reaches this reducer.
final class NavigationState {
  const NavigationState({
    this.section = Section.home,
    this.returnTo = Anchor.home,
    this.fullScreen = false,
    this.hints = false,
    this.groups,
  });
  final Section section;
  final Anchor returnTo;
  final bool fullScreen, hints;
  final ({GroupLibrary? library})? groups;
  bool get atRoot => section == Section.home && !fullScreen;
  Anchor get first => switch (section) {
    Section.home => Anchor.home,
    Section.settings => Anchor.hints,
    _ => Anchor.back,
  };
}

NavigationState reduce(NavigationState state, NavigationIntent intent) {
  if (state.fullScreen) {
    return intent is NavigationAction && intent.kind == ActionKind.back
        ? NavigationState(
            section: state.section,
            returnTo: state.returnTo,
            hints: state.hints,
          )
        : state;
  }
  final groups = state.groups;
  if (intent is OpenGroups || groups != null) {
    if (state.section != Section.settings) return state;
    final target = switch (intent) {
      OpenGroups(:final library) => (library: library),
      NavigationAction(kind: ActionKind.back) =>
        groups?.library == null ? null : (library: null),
      _ => groups,
    };
    return NavigationState(
      section: state.section,
      returnTo: state.returnTo,
      groups: target,
      hints: state.hints,
    );
  }
  return switch (intent) {
    OpenGroups() => state,
    OpenSection(:final target, :final origin) => NavigationState(
      section: target,
      returnTo: origin,
      hints: state.hints,
    ),
    NavigationAction(kind: ActionKind.back) => NavigationState(
      hints: state.hints,
    ),
    NavigationAction(kind: ActionKind.checkDisplay) => NavigationState(
      section: state.section,
      returnTo: state.returnTo,
      fullScreen: true,
      hints: state.hints,
    ),
    NavigationAction(:final kind) => NavigationState(
      section: state.section,
      returnTo: state.returnTo,
      hints: kind == ActionKind.toggleHints && !state.hints,
    ),
  };
}

final class NavigationBloc extends Bloc<NavigationIntent, NavigationState> {
  NavigationBloc() : super(const NavigationState()) {
    on<NavigationIntent>((intent, emit) {
      final before = state;
      final next = reduce(before, intent);
      emit(next);
      if (before.groups != next.groups) {
        // The editor owns initial list focus, including an empty library.
        if (next.groups == null) {
          _focus.add(Anchor.manageGroups);
        } else if (next.groups?.library == null) {
          _focus.add(before.groups?.library?.anchor ?? Anchor.live);
        }
        return;
      }
      if (next.fullScreen ||
          (before.section == next.section && !before.fullScreen))
        return;
      _focus.add(
        before.fullScreen
            ? (before.section == Section.settings
                  ? Anchor.settingsDisplay
                  : Anchor.display)
            : next.atRoot
            ? before.returnTo
            : next.first,
      );
    }, transformer: (events, mapper) => events.asyncExpand(mapper));
  }

  final _focus = StreamController<Anchor>.broadcast();
  Stream<Anchor> get requests => _focus.stream;

  @override
  Future<void> close() async {
    await super.close();
    await _focus.close();
  }
}
