import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/explore_page.dart';
import 'package:flutter_app/models/place_model.dart';

PlaceModel place(String name, {List<String> categories = const []}) {
  return PlaceModel(
    id: 1,
    latitude: 0,
    longitude: 0,
    placeName: name,
    categories: categories
        .asMap()
        .entries
        .map((e) => CategoryModel(id: e.key + 1, name: e.value, iconName: 'x'))
        .toList(),
  );
}

void main() {
  group('matchesTokenPrefixSearch', () {
    final castle = place('Edinburgh Castle', categories: ['Palace']);
    final gilmerton = place('gilmerton', categories: ['Mountain']);
    final livingston = place('livingston', categories: ['Mountain', 'Waterfall']);

    test('empty and whitespace-only queries match everything', () {
      expect(matchesTokenPrefixSearch(castle, ''), isTrue);
      expect(matchesTokenPrefixSearch(castle, '   '), isTrue);
    });

    test('single token prefix matches the place name', () {
      expect(matchesTokenPrefixSearch(gilmerton, 'gil'), isTrue);
      expect(matchesTokenPrefixSearch(castle, 'edin'), isTrue);
      expect(matchesTokenPrefixSearch(castle, 'cas'), isTrue);
    });

    test('is case-insensitive', () {
      expect(matchesTokenPrefixSearch(castle, 'EDIN'), isTrue);
      expect(matchesTokenPrefixSearch(gilmerton, 'GiL'), isTrue);
    });

    test('every query token must prefix-match some place token', () {
      expect(matchesTokenPrefixSearch(castle, 'edi cas'), isTrue);
      expect(matchesTokenPrefixSearch(castle, 'cas edi'), isTrue); // order-free
      expect(matchesTokenPrefixSearch(castle, 'edi xyz'), isFalse);
    });

    test('prefix only — mid-word fragments do not match', () {
      expect(matchesTokenPrefixSearch(castle, 'dinburgh'), isFalse);
      expect(matchesTokenPrefixSearch(castle, 'astle'), isFalse);
    });

    test('category names participate in the search', () {
      expect(matchesTokenPrefixSearch(livingston, 'water'), isTrue);
      expect(matchesTokenPrefixSearch(gilmerton, 'moun'), isTrue);
      expect(matchesTokenPrefixSearch(castle, 'pal'), isTrue);
      expect(matchesTokenPrefixSearch(gilmerton, 'water'), isFalse);
    });

    test('name and category tokens can be combined in one query', () {
      expect(matchesTokenPrefixSearch(livingston, 'living water'), isTrue);
      expect(matchesTokenPrefixSearch(gilmerton, 'gil water'), isFalse);
    });

    test('trailing/extra whitespace is ignored', () {
      expect(matchesTokenPrefixSearch(gilmerton, 'gil '), isTrue);
      expect(matchesTokenPrefixSearch(castle, '  edi   cas  '), isTrue);
    });

    test('hyphenated and comma-separated names split into tokens', () {
      final stirling = place('Stirling-Bridge, Old Town');
      expect(matchesTokenPrefixSearch(stirling, 'bridge'), isTrue);
      expect(matchesTokenPrefixSearch(stirling, 'old to'), isTrue);
    });

    test('no match returns false', () {
      expect(matchesTokenPrefixSearch(castle, 'xyz'), isFalse);
    });

    test('places without categories still match by name', () {
      final bare = PlaceModel(
          id: 9, latitude: 0, longitude: 0, placeName: 'Loch Ness');
      expect(matchesTokenPrefixSearch(bare, 'loch'), isTrue);
      expect(matchesTokenPrefixSearch(bare, 'nes'), isTrue);
      expect(matchesTokenPrefixSearch(bare, 'beach'), isFalse);
    });
  });
}
