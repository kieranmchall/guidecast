import 'package:database_core/database_core.dart';
import 'package:test/test.dart';

void main() {
  test('only static posters accept versions and a parenthesised year', () {
    for (final path in [
      '/art.v1.2/Scene%20one.jpg',
      '/art/Scene%20(2020).png',
      'https://cdn.example.org/v1.2/Scene%20one%20(2020).jpgv',
    ]) {
      expect(ListingRow.publicPoster(path), isTrue);
      expect(ListingRow.publicArtwork(path), isFalse);
    }
    for (final path in [
      '/a..b/Scene.jpg',
      '/.b/Scene.jpg',
      '/a./Scene.jpg',
      '/a/../Scene.jpg',
      '/v1.2/%2e%2e/Scene.jpg',
      '/v1.2/movie/Scene.jpg',
      '/v1.token.value/Scene.jpg',
      '/v1.2/Scene%20(signature).jpg',
      '/v1.2/Scene%20(2020).jpg?secret=value',
      '/v1.2/Scene%2520(2020).jpg',
    ]) {
      expect(ListingRow.publicPoster(path), isFalse);
    }
    expect(
      ListingRow.publicArtwork('https://static.example.org/logos/abc.jpg'),
      isTrue,
    );
  });
}
