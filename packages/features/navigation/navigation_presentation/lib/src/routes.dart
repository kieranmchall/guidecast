import 'dart:async';

import 'package:bloc/bloc.dart';

enum Section { home, live, movies, series, search, settings }

enum Anchor { home, hints, reset, settingsDisplay, back }

sealed class NavigationIntent {
  const NavigationIntent();
}

final class OpenSection extends NavigationIntent {
  const OpenSection(this.target);
  final Section target;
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
    this.fullScreen = false,
    this.hints = false,
  });
  final Section section;
  final bool fullScreen, hints;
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
        ? NavigationState(section: state.section, hints: state.hints)
        : state;
  }
  return switch (intent) {
    OpenSection(:final target) => NavigationState(
      section: target,
      hints: state.hints,
    ),
    NavigationAction(kind: ActionKind.back) => NavigationState(
      hints: state.hints,
    ),
    NavigationAction(kind: ActionKind.checkDisplay) => NavigationState(
      section: state.section,
      fullScreen: true,
      hints: state.hints,
    ),
    NavigationAction(:final kind) => NavigationState(
      section: state.section,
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
      if (next.fullScreen ||
          (before.section == next.section && !before.fullScreen))
        return;
      _focus.add(before.fullScreen ? Anchor.settingsDisplay : next.first);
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
