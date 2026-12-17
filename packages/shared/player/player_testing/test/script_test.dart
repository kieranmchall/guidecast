import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';

void main() {
  Future<MediaSource> resolve(Tune _) async =>
      MediaSource(Uri.https('fixture.invalid'), StreamFormat.mp4);
  playerContract(ScriptedPlayer.new, resolve, resolve);

  test('scripted stalls, failures and stale native callbacks', () async {
    final player = ScriptedPlayer();
    final events = player.events.toList();
    final old = await player.open(MediaKind.live, resolve);
    player.stall();
    final current = await player.open(MediaKind.onDemand, resolve);
    player.publish(PositionChanged(old, const Duration(days: 1)));
    player.interrupt(PlayerFailure.transport);
    player.dispose();
    final seen = await events;
    expect(player.commands, ['open', 'stop', 'open', 'stop']);
    expect(seen.whereType<PositionChanged>(), isEmpty);
    expect(seen.whereType<PlaybackFailed>().single.generation, current);
    expect(
      seen.whereType<PhaseChanged>().map((e) => e.phase),
      contains(PlaybackPhase.buffering),
    );
  });
}
