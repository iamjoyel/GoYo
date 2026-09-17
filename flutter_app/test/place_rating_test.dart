// Covers PlaceModel.hasRating and meetsMinRating: what "no rating" means.
//
// QA A-01: six of the 33 production places had never been rated. The API sends
// them as rating 0.0 with num_ratings 0, and the spot sheet drew "0.0" with five
// empty stars -- a confident claim that each was the worst place in the city.
// The minimum-rating filter then scored them zero too: "3 stars & up" returned
// 27 spots, exactly 33 minus those six, so a new place was invisible to anyone
// who filtered. num_ratings counts every rating, seeded or real, so zero means
// nobody has rated it -- not that it scored nothing.
import 'package:flutter_app/models/place_model.dart';
import 'package:flutter_test/flutter_test.dart';

PlaceModel _place({double rating = 0.0, int numRatings = 0}) => PlaceModel(
      id: 1,
      latitude: 55.95,
      longitude: -3.19,
      placeName: 'Vennel',
      rating: rating,
      numRatings: numRatings,
    );

void main() {
  group('hasRating', () {
    test('a place nobody has rated has no rating, not a rating of zero', () {
      expect(_place().hasRating, isFalse);
    });

    test('a place with ratings has one, whatever the score', () {
      expect(_place(rating: 1.0, numRatings: 3).hasRating, isTrue);
      expect(_place(rating: 4.9, numRatings: 117).hasRating, isTrue);
    });
  });

  group('meetsMinRating', () {
    test('with no minimum every place passes', () {
      expect(_place().meetsMinRating(0), isTrue);
      expect(_place(rating: 1.0, numRatings: 3).meetsMinRating(0), isTrue);
    });

    test('an unrated place is not judged by a rating it does not have', () {
      expect(_place().meetsMinRating(3), isTrue);
      expect(_place().meetsMinRating(4.5), isTrue);
    });

    test('a rated place is held to the minimum', () {
      final threeAndAHalf = _place(rating: 3.5, numRatings: 240);
      expect(threeAndAHalf.meetsMinRating(3), isTrue);
      expect(threeAndAHalf.meetsMinRating(4), isFalse);
      expect(_place(rating: 5.0, numRatings: 2).meetsMinRating(4.5), isTrue);
      expect(_place(rating: 1.0, numRatings: 9).meetsMinRating(3), isFalse);
    });
  });
}
