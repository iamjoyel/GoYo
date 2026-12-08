import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import '../models/place_model.dart';
import 'app_sync.dart';
import 'secure_http.dart' as http; // pinned client (SSL pinning + sanitizers)

/// Store-and-forward completion of spots with no connectivity (hill tops,
/// dead zones). Native GPS positions arrive from satellites regardless of
/// network state, and the place list (target geofences: lat/lon + category)
/// is already pre-cached on disk while online (ApiCache persists
/// /api/app/places). This service adds the remaining pieces:
///
///  1. Local geofence evaluation — the same 150 m / 200 m completion rings
///     the server enforces, computed on-device against the cached target.
///  2. A persistent completion queue — a valid offline match produces a
///     timestamped claim payload stored in SharedPreferences, surviving
///     restarts.
///  3. A background sync worker — listens to connectivity changes (plus a
///     periodic fallback tick) and pushes queued claims to the backend the
///     moment the network returns. Server verdicts stay authoritative: XP
///     is only granted by the server's verified claim on sync.
class OfflineVisitQueue {
  OfflineVisitQueue._();
  static final OfflineVisitQueue instance = OfflineVisitQueue._();

  static const _prefsKey = 'offline_visit_queue';

  /// Mirror of the server's completion rings (completion_radius_m):
  /// wide-area categories get 200 m, everything else 150 m.
  static const double baseRadiusM = 150;
  static const double largeAreaRadiusM = 200;

  /// Only for a cached place list that predates `large_area` in the payload
  /// (see [CategoryModel.largeArea]); a category that carries the flag is
  /// decided by the flag alone.
  ///
  /// These are the names the server seeds the flag from, and they must stay
  /// in step with `_seed_large_area_flags` in backend/main.py: an offline
  /// check-in judged here is later verified against the server's ring, so a
  /// name this side thinks is wide and the server does not is a claim that
  /// gets accepted on the hill and refused on sync.
  static const _largeAreaCategories = {
    'Beach', 'Waterfall', 'Cave', 'Campsite', 'Mountain',
    'Mountain peak', 'Lake',
  };

  final List<Map<String, dynamic>> _queue = [];
  bool _loaded = false;
  bool _syncing = false;

  /// Bumped by [clearForSignOut]: a sync whose request was out across a
  /// sign-out finds it changed, and touches neither the queue nor progress.
  int _generation = 0;
  Timer? _fallbackTimer;
  StreamSubscription? _connectivitySub;

  /// The one request a sync sends per claim. A seam, so tests can give the
  /// server's verdicts without a network.
  @visibleForTesting
  Future<http.Response> Function(Uri url,
          {Map<String, String>? headers, Object? body}) post =
      (url, {headers, body}) => http.post(url, headers: headers, body: body);

  /// Place ids completed offline and awaiting sync — the UI treats these as
  /// completed (ProgressSync unions them in).
  Set<int> get pendingPlaceIds =>
      _queue.map((e) => e['place_id'] as int).toSet();

  /// For sign-out and account deletion. Their `prefs.clear()` takes the copy
  /// on disk, but this one in memory outlived it: the signed-out account's
  /// pending ticks showed on the next account's map, and its queued claims
  /// were still sent, their progress applied over the next account's.
  void clearForSignOut() {
    _queue.clear();
    _loaded = true;
    _generation++;
  }

  /// The ring for a place: the widest any of its categories asks for.
  ///
  /// Per category, the server's flag wins; where it said nothing, the name
  /// fallback stands in. So a category an admin has marked narrow stays
  /// narrow even if its name is on the list above.
  static double completionRadiusM(PlaceModel place) {
    final wide = (place.categories ?? []).any((c) =>
        c.largeArea ?? _largeAreaCategories.contains(c.name));
    return wide ? largeAreaRadiusM : baseRadiusM;
  }

  /// Start the background worker. Call once at app startup.
  Future<void> init() async {
    await _load();
    // Sync instantly whenever connectivity comes back…
    _connectivitySub ??=
        Connectivity().onConnectivityChanged.listen((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      if (online && _queue.isNotEmpty) syncNow();
    });
    // …and a slow fallback tick in case the event is missed.
    _fallbackTimer ??= Timer.periodic(const Duration(seconds: 60), (_) {
      if (_queue.isNotEmpty) syncNow();
    });
    if (_queue.isNotEmpty) syncNow();
  }

  Future<void> _load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null) {
        _queue
          ..clear()
          ..addAll((jsonDecode(raw) as List).cast<Map<String, dynamic>>());
      }
    } catch (_) {}
    _loaded = true;
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(_queue));
    } catch (_) {}
  }

  /// Offline claim: evaluate the captured GPS fix against the cached
  /// geofence. Within the ring -> queue a timestamped payload and report
  /// `queued_offline`; outside -> report `too_far` with the live distance.
  /// Mirrors the server's accuracy gate so weak fixes can't fake presence.
  Future<Map<String, dynamic>> handleOffline({
    required PlaceModel place,
    required String email,
    required Position pos,
  }) async {
    await _load();

    if (pos.accuracy > 150) {
      return {'status': 'weak_gps'};
    }

    final distance = Geolocator.distanceBetween(
        pos.latitude, pos.longitude, place.latitude, place.longitude);
    final radius = completionRadiusM(place);
    if (distance > radius) {
      return {
        'status': 'too_far',
        'distance_m': distance.round(),
        'radius_m': radius.round(),
      };
    }

    // Valid spatial match — store-and-forward payload (dedup per place).
    if (!_queue.any(
        (e) => e['place_id'] == place.id && e['user_email'] == email)) {
      _queue.add({
        'place_id': place.id,
        'user_email': email,
        'lat': pos.latitude,
        'lon': pos.longitude,
        'accuracy_m': pos.accuracy,
        'captured_at': DateTime.now().toUtc().toIso8601String(),
      });
      await _persist();
      // Show as completed everywhere immediately; XP arrives on sync.
      ProgressSync.instance.completedPlaceIds.add(place.id);
      ProgressSync.instance.notify();
    }
    return {'status': 'queued_offline', 'queued': _queue.length};
  }

  /// Push every queued claim to the server. Stops at the first network
  /// failure (still offline); permanent rejections are dropped so the queue
  /// can never wedge.
  Future<void> syncNow() async {
    if (_syncing) return;
    _syncing = true;
    try {
      await _load();
      // Nobody signed in: claims kept from a session that ended wait for
      // their account (a 401 defers them, below). Sending them meanwhile was
      // a refused request a minute, for as long as the phone stayed a guest.
      final prefs = await SharedPreferences.getInstance();
      if ((prefs.getString('user_email') ?? '').isEmpty) return;
      while (_queue.isNotEmpty) {
        final item = _queue.first;
        final placeId = item['place_id'];
        final generation = _generation;
        try {
          final res = await post(
            Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/visit'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'user_email': item['user_email'],
              'lat': item['lat'],
              'lon': item['lon'],
              'accuracy_m': item['accuracy_m'],
              'captured_at': item['captured_at'],
            }),
          );
          // Signed out while it was out: the queue is the next account's
          // now, and this answer, its totals above all, belongs to no one
          // on screen.
          if (generation != _generation) break;
          if (res.statusCode == 200) {
            _queue.removeAt(0);
            await _persist();
            // Server verdict carries the real XP/level/coins totals.
            ProgressSync.instance.apply(jsonDecode(res.body));
            debugPrint('OfflineVisitQueue: synced place $placeId');
          } else if (res.statusCode >= 500 ||
              res.statusCode == 429 ||
              res.statusCode == 409 ||
              res.statusCode == 401) {
            // NOT a rejection. A 502 during a deploy or a 429 under load says
            // nothing about whether this claim is valid, and dropping it threw
            // away XP the traveller earned at the summit -- silently, and for
            // good. Stop here and try again on the next connectivity event,
            // exactly as a transport failure does.
            //
            // Nor does a 401: it says the session is over (a 30-day token, in
            // October 2026), not that the visit was wrong. The claim waits for
            // the same account to sign in again; another account's sign-in
            // empties the queue with the rest of the wipe.
            //
            // Nor does a 409: the server's "try again in a moment", sent when
            // the account's address moved under the check-in and nothing was
            // written (iamjoyel/GoYo#111). The retry ends in a 200, the 400
            // "already completed", or a 401 that waits for the sign-in.
            debugPrint('OfflineVisitQueue: place $placeId deferred '
                '(${res.statusCode})');
            break;
          } else {
            // A real verdict from the server (already completed, too far by
            // its own maths, impossible travel…): drop it. Un-mark locally
            // unless the server says it was already completed anyway.
            String detail = '';
            try {
              detail = (jsonDecode(res.body)['detail'] ?? '') as String;
            } catch (_) {}
            _queue.removeAt(0);
            await _persist();
            if (!detail.contains('already completed')) {
              ProgressSync.instance.completedPlaceIds.remove(placeId);
              ProgressSync.instance.notify();
            }
            debugPrint(
                'OfflineVisitQueue: place $placeId rejected — $detail');
          }
        } catch (_) {
          break; // still offline — retry on the next connectivity event
        }
      }
    } finally {
      _syncing = false;
    }
  }
}
