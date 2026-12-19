import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/media_controls.dart';
import 'package:playback_presentation/playback_presentation.dart';
import 'package:player_mpv/media_controls.dart'
    show MediaRegistrationFailure, MediaRegistrationStage;

void main() {
  final MediaCommands commands = (
    playback: (_) => fail('unexpected playback'),
    seek: (_, _) => fail('unexpected seek'),
    skip: (_) => fail('unexpected skip'),
  );

  test('unsupported registration has no failure', () {
    expect(connectMediaControls(commands, register: (_) => null), isNull);
  });

  test('registration stages and causes map without native errors', () {
    for (final failure in MediaRegistrationFailure.values) {
      final (stage, problem, code) = switch (failure) {
        MediaRegistrationFailure.linkage => (
          MediaRegistrationStage.link,
          MediaControlProblem.linkage,
          'MC101',
        ),
        MediaRegistrationFailure.unavailable => (
          MediaRegistrationStage.register,
          MediaControlProblem.unavailable,
          'MC201',
        ),
        MediaRegistrationFailure.unknown => (
          MediaRegistrationStage.register,
          MediaControlProblem.unknown,
          'MC299',
        ),
      };
      expect(failure.stage, stage);
      expect(
        problem.stage,
        stage == MediaRegistrationStage.link
            ? MediaControlStage.link
            : MediaControlStage.register,
      );
      expect(problem.code, code);
      expect(
        () => connectMediaControls(commands, register: (_) => throw failure),
        throwsA(problem),
      );
    }
    expect(
      () => connectMediaControls(
        commands,
        register: (_) => throw StateError('synthetic-private-error'),
      ),
      throwsA(MediaControlProblem.unknown),
    );
  });
}
