import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

void main() {
  test('input diagnostics have permanent, disjoint operation, stage and cause codes', () {
    final codes = <String>{};
    for (final operation in StreamOperation.values) {
      for (final stage in StreamStage.values) {
        for (final cause in StreamCause.values) {
          final problem = StreamProblem(operation, stage, cause);
          expect(problem.code, matches(RegExp(r'^N[0-9]{4}$')));
          expect(codes.add(problem.code), isTrue);
        }
      }
    }
    String code(StreamOperation op, StreamCause cause) =>
        StreamProblem(op, StreamStage.response, cause).code;
    expect(code(StreamOperation.open, StreamCause.unavailable), 'N1312');
    expect(code(StreamOperation.refresh, StreamCause.rateLimit), 'N2310');
    expect(code(StreamOperation.range, StreamCause.portChange), 'N4316');
    expect(code(StreamOperation.resume, StreamCause.representation), 'N6323');
    expect(code(StreamOperation.segment, StreamCause.unknown), 'N3300');
  });
}
