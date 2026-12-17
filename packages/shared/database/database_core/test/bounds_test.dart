import 'package:database_core/database_core.dart';
import 'package:test/test.dart';

void main() {
  test('bounds and identifiers reject invalid inputs before dispatch', () {
    for (final create in [
      () => ChannelId(0),
      () => ChannelGroupId(-1),
      () => ChannelPage(limit: 0),
      () => ChannelPage(limit: ChannelPage.maximum + 1),
      () => ChannelBatch([]),
      () => ChannelBatch(
        Iterable.generate(
          ChannelBatch.maximum + 1,
          (i) => ChannelRecord(ChannelId(i + 1), ChannelGroupId(1), 'News'),
        ),
      ),
    ]) {
      expect(create, throwsA(DatabaseFailure.invalid));
    }
  });
  test('reject unpaired UTF-16 before staging', () {
    for (final title in ['test\uD800', '\uDC00test']) {
      expect(
        () => ChannelRecord(ChannelId(1), ChannelGroupId(1), title),
        throwsA(DatabaseFailure.invalid),
      );
    }
  });
  test(
    'reject addresses, query parameters and credentials without echoing inputs',
    () {
      for (final title in [
        ' ',
        'https://example.invalid/live',
        'Watch ?sig=x',
        'password=example',
        'a\u0000b',
      ]) {
        expect(
          () => ChannelRecord(ChannelId(1), ChannelGroupId(1), title),
          throwsA(DatabaseFailure.invalid),
        );
      }
    },
  );
}
