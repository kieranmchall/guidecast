import 'package:flutter_test/flutter_test.dart';
import 'package:navigation_presentation/src/routes.dart';

void main() {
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
