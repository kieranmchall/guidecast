import 'package:player_core/player_core.dart';
import 'package:player_mpv/src/engine.dart'
    show MpvDiagnostics, handleSeekReply;
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';

void main() {
  for (final verified in [false, true]) {
    test(
      'only a rejected native seek carries detail, diagnostics=$verified',
      () async {
        final driver = ScriptedPlayer();
        addTearDown(driver.dispose);
        final diagnostics = verified ? MpvDiagnostics() : null;
        late Tune tune;
        Future<MediaSource> source(Tune current) async {
          tune = current;
          return MediaSource(
            Uri.https('example.invalid', '/fixture'),
            StreamFormat.mp4,
          );
        }

        Future<PlaybackFailed> failure() async =>
            await driver.events.firstWhere((event) => event is PlaybackFailed)
                as PlaybackFailed;

        await driver.open(MediaKind.onDemand, source);
        final previous = tune;
        expect(handleSeekReply(-1, driver, tune, diagnostics), isFalse);
        expect(diagnostics?.seekAccepted, isNull);
        expect(handleSeekReply(4, driver, tune, diagnostics), isTrue);
        expect(tune.active, isTrue);
        if (verified) expect(diagnostics!.seekAccepted, isTrue);
        final interrupted = failure();
        driver.interrupt(PlayerFailure.decode);
        expect((await interrupted).seekFailure, isNull);

        await driver.open(MediaKind.onDemand, source);
        handleSeekReply(-2, driver, previous, diagnostics);
        expect(tune.active, isTrue);
        if (verified) expect(diagnostics!.seekAccepted, isTrue);
        final rejected = failure();
        expect(handleSeekReply(-2, driver, tune, diagnostics), isTrue);
        expect(tune.active, isFalse);
        if (verified) expect(diagnostics!.seekAccepted, isFalse);
        final event = await rejected;
        expect(event.generation, tune.generation);
        expect(event.failure, PlayerFailure.decode);
        expect(event.seekFailure, SeekFailure.rejected);
      },
    );
  }
}
