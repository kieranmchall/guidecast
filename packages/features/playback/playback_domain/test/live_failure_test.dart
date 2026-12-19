import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

void main() {
  test('support codes are distinct, fixed and independent of translations', () {
    const suffix = {
      LiveCause.unknown: '00',
      LiveCause.missing: '01',
      LiveCause.mediaType: '02',
      LiveCause.masterPlaylist: '03',
      LiveCause.oversized: '04',
      LiveCause.invalidEncoding: '05',
      LiveCause.invalidHeader: '06',
      LiveCause.invalidSequence: '07',
      LiveCause.invalidTargetDuration: '08',
      LiveCause.targetLimit: '09',
      LiveCause.missingDuration: '10',
      LiveCause.missingSegment: '11',
      LiveCause.afterEnd: '12',
      LiveCause.empty: '13',
      LiveCause.alternateRendition: '14',
      LiveCause.key: '15',
      LiveCause.byteRange: '16',
      LiveCause.discontinuity: '17',
      LiveCause.initMap: '18',
      LiveCause.unknownFeature: '19',
      LiveCause.trackLimit: '20',
      LiveCause.frameLimit: '21',
      LiveCause.emptyInput: '22',
      LiveCause.playerError: '23',
      LiveCause.startupTimeout: '24',
      LiveCause.earlyEnd: '25',
    };
    expect(suffix.keys, unorderedEquals(LiveCause.values));
    final codes = <String>{};
    for (final (problem, operation, stage, code) in [
      (
        LiveReconnectProblem.providerHostChanged,
        LiveOperation.refresh,
        LiveFailureStage.response,
        'H226',
      ),
      (
        LiveReconnectProblem.redirectBlocked,
        LiveOperation.open,
        LiveFailureStage.unknown,
        'H127',
      ),
    ]) {
      expect(problem.operation, operation);
      expect(problem.stage, stage);
      expect(problem.code, code);
      expect(codes.add(problem.code), isTrue);
    }
    for (final cause in LiveCause.values) {
      for (final (operation, number) in [
        (LiveOperation.open, '1'),
        (LiveOperation.refresh, '2'),
        (LiveOperation.player, '3'),
      ]) {
        for (final (format, prefix) in [
          (LiveFormat.hls, 'H'),
          (LiveFormat.transportStream, 'T'),
        ]) {
          final issue = LiveIncompatibility(format, operation, cause);
          expect(issue.code, '$prefix$number${suffix[cause]}');
          expect(codes.add(issue.code), isTrue);
        }
      }
    }
  });
}
