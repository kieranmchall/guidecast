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
  test('follow displayed numeric order within one regular series only', () {
    Episode row(int? season, int number, String id, {String series = 'show'}) =>
        (
          id: (
            series: (shelf: Shelf.series, providerId: series),
            providerId: id,
          ),
          title: 'Same',
          season: season,
          number: number,
          summary: null,
          format: 'mp4',
        );
    final first = row(1, 2, '11');
    final second = row(1, 10, '3');
    final extra = row(0, 1, '4');
    final last = row(3, 1, '8');
    final ordered = orderedSeasons([
      second,
      extra,
      last,
      row(1, 4, '5', series: 'other'),
      first,
      row(null, 1, '6'),
      row(3, 0, '7'),
    ]);
    expect(nextRegularEpisode(ordered, first.id), (
      current: first,
      next: second,
    ));
    expect(nextRegularEpisode(ordered, second.id), (
      current: second,
      next: last,
    ));
    expect(nextRegularEpisode(ordered, last.id), (current: last, next: null));
    expect(nextRegularEpisode(ordered, extra.id), isNull);
    expect(nextRegularEpisode(ordered, row(1, 3, 'missing').id), isNull);
  });
}
