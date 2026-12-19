import 'package:database_core/database_core.dart';
import 'package:library_data/library_data.dart';
import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

class _Failure implements LocalDatabase {
  _Failure(this.error);
  final Object error;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw error;
}

void main() {
  for (final (error, suffix) in [
    (DatabaseFailure.invalid, '01'),
    (DatabaseFailure.busy, '02'),
    (DatabaseFailure.closed, '03'),
    (DatabaseFailure.finished, '04'),
    (DatabaseFailure.storage, '05'),
    (DatabaseFailure.migration, '06'),
    (StateError('private-marker'), '00'),
  ]) {
    test('distinguishes membership and position failure $suffix', () {
      final store = StoredChannelGroups(_Failure(error));
      Matcher redacted(String stage) => throwsA(
        isA<ChannelGroupFailure>()
            .having((failure) => failure.code, 'code', 'CG$stage$suffix')
            .having(
              (failure) => failure.toString(),
              'message',
              isNot(contains('private-marker')),
            ),
      );
      expect(() => store.memberships('3', 0, 7), redacted('1'));
      expect(() => store.position('3', 'g'), redacted('2'));
    });
  }
}
