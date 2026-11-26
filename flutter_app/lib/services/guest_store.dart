import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'account_identity.dart';
import 'saved_spots_store.dart';

/// Device-local storage for guests (no account). Saved spots and itinerary
/// history live in SharedPreferences: they survive app restarts but are
/// wiped when the app is uninstalled — temporary by design.
///
/// History records use the same shape as the server's
/// `/api/app/users/{email}/itineraries` records, with a *negative* id to
/// mark them as device-local (server ids are positive).
///
/// On login, [migrateToAccount] pushes everything to the user's account and
/// clears the local copies the server took; whatever it could not upload is
/// retried on each launch while signed in, so nothing saved as a guest is
/// lost.
class GuestStore {
  GuestStore._();

  static const _savedKey = 'guest_saved_place_ids';
  static const _historyKey = 'guest_itinerary_history';
  static const maxHistory = 10;

  /// Swappable for tests; in production the one pinned client, so the
  /// Bearer token and API telemetry still apply. A static field is built on
  /// first read, so a test that swaps it first never builds the real one.
  @visibleForTesting
  static http.Client client = http.pinnedClient;

  /// The sign-in spinner waits on the migration, one request at a time: at
  /// 30 s each, a dead network held it for minutes. A spot that times out
  /// stays on the device for the retry, so a long wait buys nothing. Same
  /// deadline as SavedSpotsStore.
  static const _timeout = Duration(seconds: 10);

  // ── Saved spots ──────────────────────────────────────────────────────

  static Future<Set<int>> savedPlaceIds() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_savedKey) ?? [])
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
  }

  /// Reads the list, changes it and writes it back with no await between the
  /// read and the write: setStringList updates prefs' copy in memory at
  /// once, so no other change can land in between. A read and a write each
  /// behind their own await let the sign-in migration and a signed-in unsave
  /// interleave, and one wrote back the spot the other had just removed.
  static Future<void> _updateSaved(void Function(Set<int> ids) change) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = (prefs.getStringList(_savedKey) ?? [])
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
    change(ids);
    await prefs.setStringList(
        _savedKey, ids.map((e) => e.toString()).toList());
  }

  static Future<void> addSavedPlace(int id) =>
      _updateSaved((ids) => ids.add(id));

  static Future<void> removeSavedPlace(int id) =>
      _updateSaved((ids) => ids.remove(id));

  static Future<void> clearSavedPlaces() => _updateSaved((ids) => ids.clear());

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

  /// The save route's own answer for a spot that does not exist or that
  /// this account cannot see: final, unlike a 500. Only that body counts --
  /// a bare 404 from a proxy or a misrouted request says nothing about the
  /// spot, and dropping on it would lose every guest spot to one bad deploy.
  static bool _spotGone(int status, String body) {
    if (status != 404) return false;
    try {
      final decoded = jsonDecode(body);
      return decoded is Map && decoded['detail'] == 'Place not found';
    } catch (_) {
      return false;
    }
  }

  /// Pushes guest data to the signed-in account; only what the server took
  /// leaves the device. Saved spots go up one by one (the endpoint is
  /// idempotent); history transfers oldest-first until the server's 10-slot
  /// cap is hit — anything that doesn't fit stays on the device.
  ///
  /// The device's saved spots used to be cleared after the loop whatever the
  /// replies said, so a spot whose POST failed (offline at sign-in, a 401
  /// race, a 500) was gone for good. Now it stays, and MainScreen's
  /// `_checkAuth` runs this again on every launch and sign-in until the
  /// server takes it. Waiting for the next sign-in instead retried nothing:
  /// a signed-in traveller never sees the guest lists, and sign-out's
  /// `prefs.clear()` wipes them first. With nothing left over it sends
  /// nothing.
  ///
  /// A throw is the network (offline, or the deadline), not the one spot, so
  /// it ends the run: on a dead network every further request held the
  /// sign-in spinner another 10 s. A refusal is about one spot (a 500 on its
  /// row), so the next still goes. A spot the server says is gone (deleted,
  /// rejected, someone else's pending one) leaves the device: it never will.
  static Future<void> migrateToAccount(String email) async {
    final account = Uri.encodeComponent(email);
    final key = email.trim().toLowerCase();
    final prefs = await SharedPreferences.getInstance();
    // Signed out, or into someone else, mid-migration: the session in prefs
    // is no longer this account's, so nothing more goes out under it. By
    // session (AccountIdentity.session), not only the address: another
    // account given this address since is someone else, and this device's
    // guest spots are not theirs.
    final session = AccountIdentity.session(prefs);
    bool stillSignedIn() =>
        (prefs.getString('user_email') ?? '').trim().toLowerCase() == key &&
        AccountIdentity.session(prefs) == session;

    final accepted = <int>{};
    // Deleted, rejected, or someone else's pending spot since it was saved:
    // the server will never take it, so it leaves the device too rather
    // than going up again on every launch.
    final gone = <int>{};
    var networkFailed = false;
    for (final id in await savedPlaceIds()) {
      if (!stillSignedIn()) break;
      try {
        final res = await client
            .post(Uri.parse('${ApiConfig.baseUrl}/api/app/users/'
                '$account/saved-places/$id'))
            .timeout(_timeout);
        if (res.statusCode == 200) {
          accepted.add(id);
        } else if (_spotGone(res.statusCode, res.body)) {
          gone.add(id);
        }
      } catch (e) {
        debugPrint('Guest spot migration failed for $id: $e');
        networkFailed = true;
        break;
      }
    }
    if (accepted.isNotEmpty || gone.isNotEmpty) {
      // Read again, not the list from before the loop: a sign-out meanwhile
      // wiped prefs, and must not get the guest's spots written back; and a
      // signed-in unsave meanwhile removed its spot, which must stay gone.
      await _updateSaved((ids) => ids
        ..removeAll(accepted)
        ..removeAll(gone));
    }
    if (!stillSignedIn()) return;
    // The account's set just changed, so the store asks again. Forced: a
    // load already out was sent before the uploads and cannot show them.
    // Nothing taken, nothing changed — the usual sign-in, with no guest
    // spots, waits on no extra GET.
    if (accepted.isNotEmpty) await SavedSpotsStore.instance.load(force: true);
    if (networkFailed) return;

    // History POSTs are not idempotent: a record the server committed just
    // after the deadline stays here, and the retry sends it again as a
    // duplicate. Rare, and accepted as such.
    final taken = <Object?>{};
    for (final rec in (await history()).reversed) {
      if (!stillSignedIn()) break;
      try {
        final res = await client.post(
          Uri.parse('${ApiConfig.baseUrl}/api/app/users/$account/itineraries'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'name': rec['name'] ?? 'My itinerary',
            'payload': rec['payload'] ?? {},
            'plan': rec['plan'] ?? {},
          }),
        ).timeout(_timeout);
        if (res.statusCode == 200) {
          taken.add(rec['id']);
        } else {
          break; // account history full — keep the rest on the device
        }
      } catch (e) {
        debugPrint('Guest history migration failed: $e');
        break;
      }
    }
    if (taken.isEmpty) return;
    // As for the spots: read again, so a sign-out's wipe stays wiped.
    await _writeHistory(
        (await history())..removeWhere((r) => taken.contains(r['id'])));
  }
}
