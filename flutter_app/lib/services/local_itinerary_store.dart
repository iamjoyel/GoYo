import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Device-local "Saved itineraries" — distinct from History.
///
/// History is the automatic rolling log of the last 10 builds (server-side
/// for logged-in users, GuestStore for guests). This store is the manual
/// Save button: the full plan JSON lives in SharedPreferences, so a saved
/// itinerary opens instantly and **without any internet connection**.
///
/// Records mirror the history record shape ({id, name, created_at,
/// completed_days, payload, plan}) so the existing load path can consume
/// them unchanged. Ids are negative timestamps (device-local convention).
class LocalItineraryStore {
  LocalItineraryStore._();

  static const _key = 'local_saved_itineraries';

  static Future<List<Map<String, dynamic>>> list() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _write(List<Map<String, dynamic>> records) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(records));
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  /// Whether a copy of the trip shared as [ref] is kept here already.
  static Future<bool> hasShared(String ref) async =>
      (await list()).any((r) => r['shared_ref'] == ref);

  /// Saves a plan for offline viewing (newest first). Returns the record.
  /// [sharedRef] marks a copy of somebody else's trip: opening it must not
  /// bring in this traveller's own last answers ([forgetTripAnswers]).
  static Future<Map<String, dynamic>> save({
    required String name,
    required Map<String, dynamic> payload,
    required Map<String, dynamic> plan,
    List<int> completedDays = const [],
    String? sharedRef,
  }) async {
    final records = await list();
    final now = DateTime.now();
    final record = {
      'id': -now.millisecondsSinceEpoch,
      'name': name,
      'created_at':
          '${now.year}-${_two(now.month)}-${_two(now.day)} ${_two(now.hour)}:${_two(now.minute)}',
      'completed_days': completedDays,
      'payload': payload,
      'plan': plan,
      'shared_ref': ?sharedRef,
    };
    records.insert(0, record);
    await _write(records);
    return record;
  }

  static Future<void> delete(int id) async {
    final records = await list();
    records.removeWhere((r) => r['id'] == id);
    await _write(records);
  }

  static Future<void> clear() => _write([]);

  static Future<void> updateCompletedDays(int id, List<int> days) async {
    final records = await list();
    for (final r in records) {
      if (r['id'] == id) r['completed_days'] = days;
    }
    await _write(records);
  }
}
