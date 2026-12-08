/// Seeded synthetic UK place sets for the cluster tests: dense towns with
/// open country between them, which is the shape the real list has.
///
/// Not a `_test` file, so it never runs by itself. The same seed always gives
/// the same set, so a failing case can be replayed exactly.
library;

import 'dart:math' as math;

import 'package:flutter_app/services/place_clusters.dart';

// The UK's box, as the real list fills it.
const double _south = 50.0, _north = 58.6;
const double _west = -6.0, _east = 1.7;

const int _towns = 60;

/// [n] places with ids 1..n.
///
/// [_towns] towns are scattered over the box. Three places in five sit near
/// a town, spread as a Gaussian of 0.08° of latitude by 0.12° of longitude
/// (about 9 km north–south by 8 km east–west); the rest are uniform over the
/// box, the way spots out in the country are.
List<ClusterPoint> ukPoints(int n, {int seed = 7}) {
  final rnd = math.Random(seed);
  final towns = [
    for (var i = 0; i < _towns; i++)
      (lat: _between(rnd, _south, _north), lon: _between(rnd, _west, _east)),
  ];
  return [
    for (var id = 1; id <= n; id++)
      if (id % 5 < 3)
        _nearTown(id, rnd, towns[rnd.nextInt(_towns)])
      else
        ClusterPoint(
          id,
          _between(rnd, _south, _north),
          _between(rnd, _west, _east),
        ),
  ];
}

/// The same places as `/api/app/places` rows, for tests that feed Explore
/// through its fetcher.
List<Map<String, dynamic>> ukPlacesJson(int n, {int seed = 7}) => [
  for (final p in ukPoints(n, seed: seed))
    {
      'id': p.id,
      'latitude': p.lat,
      'longitude': p.lon,
      'place_name': 'Spot ${p.id}',
      'rating': 4.0,
      'num_ratings': 1,
      'categories': [],
    },
];

ClusterPoint _nearTown(
  int id,
  math.Random rnd,
  ({double lat, double lon}) town,
) => ClusterPoint(
  id,
  town.lat + 0.08 * _gauss(rnd),
  town.lon + 0.12 * _gauss(rnd),
);

double _between(math.Random rnd, double lo, double hi) =>
    lo + rnd.nextDouble() * (hi - lo);

/// A standard normal draw (Box–Muller). 1 − u keeps the log off zero.
double _gauss(math.Random rnd) {
  final u = 1 - rnd.nextDouble();
  final v = rnd.nextDouble();
  return math.sqrt(-2 * math.log(u)) * math.cos(2 * math.pi * v);
}
