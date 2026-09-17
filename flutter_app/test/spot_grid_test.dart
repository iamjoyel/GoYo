import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/explore_page.dart';

void main() {
  group('spotRows', () {
    test('fills rows left to right and leaves the remainder last', () {
      expect(spotRows([1, 2, 3, 4, 5, 6, 7], 3), [
        [1, 2, 3],
        [4, 5, 6],
        [7],
      ]);
    });

    test('an even split has no short row', () {
      expect(spotRows([1, 2, 3, 4], 2), [
        [1, 2],
        [3, 4],
      ]);
    });

    test('one column is one card per row', () {
      expect(spotRows([1, 2], 1), [
        [1],
        [2],
      ]);
    });

    test('nothing to show is no rows', () {
      expect(spotRows(<int>[], 3), isEmpty);
    });

    test('fewer than one column is treated as one', () {
      expect(spotRows([1, 2], 0), [
        [1],
        [2],
      ]);
    });
  });
}
