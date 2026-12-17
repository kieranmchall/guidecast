import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:test/test.dart';

void main() {
  test('identity is scoped to the media family and pages are immutable', () {
    final items = [
      for (final shelf in Shelf.values)
        Listing((shelf: shelf, providerId: '1'), 'Pilot'),
    ];
    final page = ListingPage(Shelf.live, 0, 1, [items.first]);
    expect(items.map((e) => e.id).toSet(), hasLength(3));
    expect(page.items.clear, throwsUnsupportedError);
    expect(page.items.first.subtitle, isNull);
    expect(page.range, '1–1 of 1');
    expect(page.hasMore, isFalse);
  });
}
