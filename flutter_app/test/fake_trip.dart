import 'package:flutter_app/models/place_model.dart';

/// Two days in Skye as the planner builds them, from a stay with a name.
Map<String, dynamic> tripPlan({bool stay = true, bool times = true}) => {
      'schema_version': 2,
      'summary': {'travel_mode': 'driving'},
      'days': [
        for (var i = 0; i < 2; i++)
          {
            'day_index': i,
            'date': '2027-03-1${2 + i}',
            'legs': [
              if (stay)
                {'type': 'stay', 'kind': 'stay', 'name': 'Rose Cottage',
                  if (times) 'departure_time': '09:00'},
              {'type': 'travel', 'kind': 'travel',
                if (times) ...{'distance_km': 4.2, 'duration_minutes': 9}},
              {'type': 'spot', 'kind': 'spot', 'place_id': 41 + i,
                'name': i == 0 ? 'Fairy Pools' : 'Old Man of Storr',
                'latitude': 57.25, 'longitude': -6.27,
                'duration_minutes': 90,
                if (times) 'arrival_time': '09:10'},
              {'type': 'free', 'kind': 'free'},
            ],
          },
      ],
    };

ItineraryPlan aTrip() => ItineraryPlan.fromJson(tripPlan());

const Map<String, dynamic> tripRequest = {
  'area': {
    'name': 'Isle of Skye, Highland, Scotland', 'osm_type': 'relation',
    'osm_id': 5, 'bbox': [57.0, 57.7, -6.8, -5.6],
  },
  'start_date': '2027-03-12',
  'end_date': '2027-03-13',
  'travel_mode': 'driving',
};

/// How a message in a chat describes it.
Map<String, dynamic> tripCard(
        {bool mine = false, bool shared = true, String ref = 't-1'}) =>
    shared
        ? {
            'ref': ref, 'title': 'Skye in spring',
            'destination': 'Isle of Skye',
            'start_date': '2027-03-12', 'end_date': '2027-03-13', 'days': 2,
            'cover_url': null, 'shared': true, 'mine': mine,
          }
        : {
            'ref': null, 'title': null, 'destination': null,
            'start_date': null, 'end_date': null, 'days': null,
            'cover_url': null, 'shared': false, 'mine': mine,
          };

/// The whole of it, as a friend is sent it when the stay is kept back.
Map<String, dynamic> tripBody({bool mine = false}) => {
      ...tripCard(mine: mine),
      'plan': tripPlan(stay: false, times: false),
      'payload': null,
      'places': [
        {
          'id': 41, 'place_name': 'Fairy Pools', 'latitude': 57.25,
          'longitude': -6.27, 'categories': [], 'status': 'approved',
        },
      ],
    };
