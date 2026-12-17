import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

void main() {
  test(
    'keep the ID across renames and choose the nearest surviving neighbour',
    () {
      const first = (id: 'a', title: 'Local', hidden: false);
      const next = (id: 'b', title: 'Local', hidden: false);
      expect(neighbour([first, next], 'b', 0), next);
      expect(neighbour([first, next], 'missing', 1), next);
      expect(neighbour([first, next], 'missing', 8), next);
      expect(neighbour([], 'missing', 0), isNull);
      expect(neighbour([first], null, 0), isNull);
    },
  );
}
