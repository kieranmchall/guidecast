import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:test/test.dart';

void main() {
  test('sort numerically with specials first and unknown numbers last', () {
    const show = (shelf: Shelf.series, providerId: 'same');
    Episode row(int? s, int? e, String id) => (
      id: (series: show, providerId: id),
      title: 'Same',
      season: s,
      number: e,
      summary: null,
      format: 'mp4',
    );
    final sorted = orderedSeasons([
      row(10, 1, 'ten'),
      row(null, null, 'missing'),
      row(2, 10, 'b'),
      row(0, 1, 'special'),
      row(1, 1, 'one'),
      row(2, null, 'c'),
      row(2, 2, 'a'),
    ]);
    expect(sorted.map((s) => s.number), [0, 1, 2, 10, null]);
    expect(sorted[2].episodes.map((e) => e.id.providerId), ['a', 'b', 'c']);
  });
}
