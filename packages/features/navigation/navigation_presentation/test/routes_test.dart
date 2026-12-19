import 'package:flutter_test/flutter_test.dart';
import 'package:navigation_presentation/src/routes.dart';

void main() {
  test(
    'group editors unwind to their chooser, Settings and the invoking shortcut',
    () async {
      final bloc = NavigationBloc();
      final focus = <Anchor>[];
      final states = <NavigationState>[];
      bloc.requests.listen(focus.add);
      bloc.stream.listen(states.add);
      bloc
        ..add(const OpenGroups())
        ..add(const OpenSection(Section.settings, origin: Anchor.settings))
        ..add(const NavigationAction(ActionKind.toggleHints))
        ..add(const OpenGroups())
        ..add(const OpenGroups(GroupLibrary.series))
        ..add(const NavigationAction(ActionKind.back))
        ..add(const NavigationAction(ActionKind.back))
        ..add(const NavigationAction(ActionKind.back));
      await bloc.close();
      final pages = states.where((state) => state.groups != null);
      expect(pages.map((state) => state.groups!.library), [
        null,
        GroupLibrary.series,
        null,
      ]);
      expect(
        pages.every(
          (state) => state.section == Section.settings && state.hints,
        ),
        isTrue,
      );
      expect(states.last.atRoot, isTrue);
      expect(focus, [
        Anchor.hints,
        Anchor.live,
        Anchor.series,
        Anchor.manageGroups,
        Anchor.settings,
      ]);
    },
  );
  test(
    'ordered navigation, top layer first, return to invoking controls',
    () async {
      final bloc = NavigationBloc();
      final requests = <Anchor>[];
      final states = <NavigationState>[];
      bloc.requests.listen(requests.add);
      bloc.stream.listen(states.add);
      bloc.add(const OpenSection(Section.settings, origin: Anchor.settings));
      for (final action in [
        ActionKind.toggleHints,
        ActionKind.checkDisplay,
        ActionKind.back,
        ActionKind.back,
      ]) {
        bloc.add(NavigationAction(action));
      }
      await bloc.close();
      expect(states.map((state) => state.fullScreen), [
        false,
        false,
        true,
        false,
        false,
      ]);
      expect(states.last.atRoot, isTrue);
      expect(states.last.hints, isTrue);
      expect(requests, [Anchor.hints, Anchor.settingsDisplay, Anchor.settings]);
    },
  );
}
