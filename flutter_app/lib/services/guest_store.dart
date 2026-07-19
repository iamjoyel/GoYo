import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';

/// Device-local storage for guests (no account). Saved spots and itinerary
/// history live in SharedPreferences: they survive app restarts but are
/// wiped when the app is uninstalled — temporary by design.
///
/// History records use the same shape as the server's
/// `/api/app/users/{email}/itineraries` records, with a *negative* id to
/// mark them as device-local (server ids are positive).
///
/// On login, [migrateToAccount] pushes everything to the user's account and
/// clears the local copies, so nothing saved as a guest is lost.
class GuestStore {
  GuestStore._();

  static const _savedKey = 'guest_saved_place_ids';
  static const _historyKey = 'guest_itinerary_history';
  static const maxHistory = 10;

  // ── Saved spots ──────────────────────────────────────────────────────

  static Future<Set<int>> savedPlaceIds() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_savedKey) ?? [])
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
  }

  static Future<void> _writeSaved(Set<int> ids) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        _savedKey, ids.map((e) => e.toString()).toList());
  }

  static Future<void> addSavedPlace(int id) async {
    final ids = await savedPlaceIds();
    ids.add(id);
    await _writeSaved(ids);
  }

  static Future<void> removeSavedPlace(int id) async {
    final ids = await savedPlaceIds();
    ids.remove(id);
    await _writeSaved(ids);
  }

  static Future<void> clearSavedPlaces() => _writeSaved({});

  // ── Itinerary history ────────────────────────────────────────────────

  static Future<List<Map<String, dynamic>>> history() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_historyKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _writeHistory(
      List<Map<String, dynamic>> records) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_historyKey, jsonEncode(records));
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  /// Stores a new record (newest first). Returns it, or null when the
  /// history already holds [maxHistory] itineraries. With [evictOldest]
  /// the log rolls instead: the oldest record is dropped to make room.
  static Future<Map<String, dynamic>?> addHistory({
    required String name,
    required Map<String, dynamic> payload,
    required Map<String, dynamic> plan,
    bool evictOldest = false,
  }) async {
    final records = await history();
    while (evictOldest && records.length >= maxHistory) {
      records.removeLast(); // newest first, so the last entry is the oldest
    }
    if (records.length >= maxHistory) return null;
    final now = DateTime.now();
    final record = {
      'id': -now.millisecondsSinceEpoch, // negative = device-local
      'name': name,
      'created_at':
          '${now.year}-${_two(now.month)}-${_two(now.day)} ${_two(now.hour)}:${_two(now.minute)}',
      'completed_days': <int>[],
      'payload': payload,
      'plan': plan,
    };
    records.insert(0, record);
    await _writeHistory(records);
    return record;
  }

  static Future<void> deleteHistory(int id) async {
    final records = await history();
    records.removeWhere((r) => r['id'] == id);
    await _writeHistory(records);
  }

  static Future<void> clearHistory() => _writeHistory([]);

  static Future<void> updateCompletedDays(int id, List<int> days) async {
    final records = await history();
    for (final r in records) {
      if (r['id'] == id) r['completed_days'] = days;
    }
    await _writeHistory(records);
  }

  // ── Login migration ──────────────────────────────────────────────────

  /// Pushes guest data to the freshly logged-in account, then clears the
  /// local copies. Saved spots always transfer (the endpoint is idempotent);
  /// history transfers oldest-first until the server's 10-slot cap is hit —
  /// anything that doesn't fit stays on the device.
  static Future<void> migrateToAccount(String email) async {
    final ids = await savedPlaceIds();
    for (final id in ids) {
      try {
        await http.post(Uri.parse(
            '${ApiConfig.baseUrl}/api/app/users/$email/saved-places/$id'));
      } catch (e) {
        debugPrint('Guest spot migration failed for $id: $e');
      }
    }
    await clearSavedPlaces();

    final records = await history();
    final remaining = List<Map<String, dynamic>>.from(records);
    for (final rec in records.reversed) {
      try {
        final res = await http.post(
          Uri.parse('${ApiConfig.baseUrl}/api/app/users/$email/itineraries'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'name': rec['name'] ?? 'My itinerary',
            'payload': rec['payload'] ?? {},
            'plan': rec['plan'] ?? {},
          }),
        );
        if (res.statusCode == 200) {
          remaining.removeWhere((r) => r['id'] == rec['id']);
        } else {
          break; // account history full — keep the rest on the device
        }
      } catch (e) {
        debugPrint('Guest history migration failed: $e');
        break;
      }
    }
    await _writeHistory(remaining);
  }
}
