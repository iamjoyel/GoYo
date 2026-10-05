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

  // The server's fuzzy answer (GET /api/app/places/fuzzy) decides the list
  // once it is in; until then -- typing, offline, a failed request -- the
  // local prefix match keeps the list responding on every keystroke.
  group('fuzzy search ranks', () {
    PlaceModel spot(int id, String name, {double rating = 0, int reviews = 0}) =>
        PlaceModel(
            id: id,
            latitude: 0,
            longitude: 0,
            placeName: name,
            rating: rating,
            numRatings: reviews);

    final hill = spot(1, 'Calton Hill', rating: 4.8, reviews: 40);
    final museum = spot(2, 'National Museum of Scotland', rating: 4.9);
    final castle = spot(3, 'Edinburgh Castle', rating: 4.6, reviews: 90);

    test('parses ids and scores and keeps the query it answered', () {
      final ranks = SearchRanks.fromJson({
        'query': 'musuem',
        'results': [
          {'id': 2, 'score': 0.7},
          {'id': '9', 'score': 0.5}, // a string id is read, not thrown on
          {'score': 0.4}, // no id: skipped
        ],
      });
      expect(ranks.query, 'musuem');
      expect(ranks.scores, {2: 0.7, 9: 0.5});
    });

    test('a fresh answer decides the matches, typos included', () {
      final ranks = SearchRanks('musuem', {2: 0.7});
      expect(matchesSearch(museum, 'musuem', ranks), isTrue);
      expect(matchesSearch(hill, 'musuem', ranks), isFalse);
    });

    test('the answer only ever adds to what the prefix match finds', () {
      // A capped or differently tokenised answer must not hide a spot the
      // traveller can see matches what they typed.
      final ranks = SearchRanks('edi', const {});
      expect(matchesSearch(castle, 'edi', ranks), isTrue);
    });

    test('an answer to an older query is ignored for membership', () {
      // The traveller kept typing: "cal" was answered, "calt" is on screen.
      final stale = SearchRanks('cal', {2: 0.9});
      expect(matchesSearch(museum, 'calt', stale), isFalse);
      expect(matchesSearch(hill, 'calt', stale), isTrue,
          reason: 'the local prefix match answers until the server does');
    });

    test('with no answer at all the local prefix match still filters', () {
      expect(matchesSearch(castle, 'edi cas', null), isTrue);
      expect(matchesSearch(hill, 'edi cas', null), isFalse);
    });

    test('a blank query matches everything', () {
      expect(matchesSearch(hill, '  ', SearchRanks('x', const {})), isTrue);
    });

    test('ranked spots come first, best score first, then rating', () {
      final ranks = SearchRanks('q', {1: 0.6, 3: 0.9});
      final list = [museum, hill, castle]
        ..sort((a, b) => compareSearchOrder(a, b, ranks));
      expect(list.map((p) => p.id), [3, 1, 2]);
    });

    test('without ranks the order is the old one: rating, then reviews', () {
      final tied = spot(4, 'Tied', rating: 4.6, reviews: 10);
      final list = [tied, hill, castle, museum]
        ..sort((a, b) => compareSearchOrder(a, b, null));
      expect(list.map((p) => p.id), [2, 1, 3, 4]);
    });
  });
}
