import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/itinerary_state.dart';

/// Buzzes the phone (3 pulses) when the user comes within
/// [alertRadiusMeters] of a spot that is scheduled for *today* in the built
/// itinerary — a spot on Day 2 only triggers on Day 2's date.
///
/// Each spot alerts at most once per day. The feature can be turned off from
/// Account settings ("Nearby spot alerts"); the preference is persisted.
/// Monitoring runs while the app is open (foreground) and only while an
/// itinerary actually exists, so there is no idle GPS drain.
class ProximityAlertService {
  ProximityAlertService._();

  static final ProximityAlertService instance = ProximityAlertService._();

  static const String prefKey = 'goyo_proximity_alerts';
  static const String _alertedKey = 'goyo_proximity_alerted';

  /// The ring has to be wider than the error on the fix that tests it.
  ///
  /// This was 100 m, read against a LocationAccuracy.medium stream whose own
  /// error is about that -- so the buzz fired from the wrong side of the
  /// street, or never fired at all, and nothing gated on accuracy the way the
  /// completion geofence does. 200 m with a gate is honest about what a
  /// battery-cheap fix can actually tell us.
  static const double alertRadiusMeters = 200;

  /// A fix looser than this cannot say whether you are inside the ring, so it
  /// is ignored rather than guessed with.
  static const double _maxUsableAccuracyM = 150;

  StreamSubscription<Position>? _subscription;

  /// `yyyy-MM-dd:placeId` entries — one alert per spot per day.
  ///
  /// Persisted, because it never was: the doc above has always promised one
  /// alert per day, and this set lived only in memory, so killing and
  /// reopening the app beside a scheduled spot buzzed the traveller again,
  /// every time.
  final Set<String> _alerted = {};
  bool _alertedLoaded = false;

  Future<void> _loadAlerted() async {
    if (_alertedLoaded) return;
    _alertedLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _alerted.addAll(prefs.getStringList(_alertedKey) ?? const []);
    } catch (_) {
      // Worst case we buzz once more than promised.
    }
  }

  Future<void> _rememberAlerted(String today) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Only today's keys are worth keeping; yesterday's can never match again.
      final keep = _alerted.where((k) => k.startsWith('$today:')).toList();
      _alerted
        ..clear()
        ..addAll(keep);
      await prefs.setStringList(_alertedKey, keep);
    } catch (_) {}
  }

  Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    // Proximity buzzes are device notifications, so the master
    // "Device notifications" switch gates them too.
    final deviceNotifs = prefs.getBool('notif_device') ?? true;
    return deviceNotifs && (prefs.getBool(prefKey) ?? true);
  }

  Future<void> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefKey, value);
    await syncWithPlan();
  }

  /// Call whenever the built plan changes (generate, quick build, history
  /// load, logout) or the setting is toggled. Starts watching the location
  /// only when alerts are enabled and a plan exists; stops otherwise.
  Future<void> syncWithPlan() async {
    final plan = ItineraryGlobalState.instance.builtPlan;
    if (plan == null || plan.days.isEmpty || !await isEnabled()) {
      await _stop();
      return;
    }
    if (_subscription != null) return; // already watching
    if (!await _ensurePermission()) return;
    await _loadAlerted();

    // Battery-efficient tracking: medium accuracy (cell/wifi assisted) with a
    // coarse distance filter is plenty for 150-200 m completion rings, and
    // avoids keeping the GPS radio hot. The precise high-accuracy fix happens
    // only once, on demand, when the user slides to complete a spot.
    _subscription = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.medium,
        distanceFilter: 60, // metres of movement between updates
      ),
    ).listen(_onPosition, onError: (e) => debugPrint('Proximity alerts: $e'));
  }

  Future<bool> _ensurePermission() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return false;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      return permission == LocationPermission.always ||
          permission == LocationPermission.whileInUse;
    } catch (e) {
      debugPrint('Proximity alerts permission error: $e');
      return false;
    }
  }

  Future<void> _stop() async {
    await _subscription?.cancel();
    _subscription = null;
  }

  void _onPosition(Position pos) {
    final plan = ItineraryGlobalState.instance.builtPlan;
    if (plan == null) return;
    // An Approximate-location grant reports kilometres. Buzzing on that would
    // be inventing a proximity nobody measured.
    if (pos.accuracy > _maxUsableAccuracyM) return;

    final now = DateTime.now();
    final today = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';

    for (final day in plan.days) {
      if (day.date != today) continue; // itinerary day must match today
      for (final leg in day.legs) {
        if (leg.type != 'spot' ||
            leg.latitude == null ||
            leg.longitude == null) {
          continue;
        }
        final key = '$today:${leg.placeId ?? leg.name}';
        if (_alerted.contains(key)) continue;
        final distance = Geolocator.distanceBetween(
            pos.latitude, pos.longitude, leg.latitude!, leg.longitude!);
        if (distance <= alertRadiusMeters) {
          _alerted.add(key);
          unawaited(_rememberAlerted(today));
          _vibrateThreeTimes();
        }
      }
    }
  }

  Future<void> _vibrateThreeTimes() async {
    for (int i = 0; i < 3; i++) {
      await HapticFeedback.vibrate();
      await HapticFeedback.heavyImpact();
      await Future.delayed(const Duration(milliseconds: 450));
    }
  }
}
