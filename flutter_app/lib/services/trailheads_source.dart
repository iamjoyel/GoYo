import '../api_config.dart';
import '../models/trailhead.dart';
import 'api_cache.dart';

/// A spot's trailheads from GET /api/app/places/{id}/trailheads, held in
/// memory for an hour, the same way fetchWeekHours holds a spot's week (see
/// its comment for why neither is persisted). Null for any failure, which
/// hides the Trailhead card: a failed load is not "no trailheads".
///
/// The sheet calls this only for a spot with `trailheadsEnabled`, so a spot
/// without them costs no request.
Future<List<Trailhead>?> fetchTrailheadsFor(int placeId) async {
  final body = await ApiCache.instance.get(
    Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/trailheads'),
    ttl: const Duration(hours: 1),
  );
  return body == null ? null : TrailheadList.tryParse(body);
}
