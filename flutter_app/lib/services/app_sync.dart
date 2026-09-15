import 'package:flutter/foundation.dart';

import 'coin_vault.dart';
import 'offline_visit_queue.dart';

/// App-wide live-update signals.
///
/// The main tabs live in an [IndexedStack], so each page's `initState` runs
/// once and its data would otherwise go stale until a manual refresh. These
/// singletons let any page broadcast a change (spot saved, place completed)
/// and every listening page reacts instantly.

/// Fires whenever the set of saved spots changes anywhere in the app
/// (explore bookmark, saved-grid unsave, clear-all, guest or account).
class SavedSpotsSync extends ChangeNotifier {
  SavedSpotsSync._();
  static final SavedSpotsSync instance = SavedSpotsSync._();

  void bump() => notifyListeners();
}

/// Fires when the signed-in account changes — a sign-in, a sign-out, or an
/// account deletion.
///
/// Those three moments used to be handled by pushing a fresh [MainScreen]
/// from wherever they happened, which reset the tabs but also moved the
/// visible shell out from under main.dart's theme listener — so the palette
/// froze until something unrelated rebuilt it. The shell already knows how to
/// re-check auth; it only needed telling. Announcing it here rather than
/// passing a callback down follows the same reasoning as [ExploreFocus]
/// below: account deletion happens three screens deep, and threading a
/// callback through every page in between is how that gets skipped.
class AuthSync extends ChangeNotifier {
  AuthSync._();
  static final AuthSync instance = AuthSync._();

  void bump() => notifyListeners();
}

/// Deep-link into the Explore tab: the home page (highlights, top
/// destinations, category chips) requests a spot or category, then switches
/// tabs; the Explore page consumes the request when it can fulfil it.
class ExploreFocus extends ChangeNotifier {
  ExploreFocus._();
  static final ExploreFocus instance = ExploreFocus._();

  int? pendingPlaceId;
  String? pendingCategory;

  /// Home's locate button: show the traveller on the map. Explore asks for
  /// location itself, the way its own button does.
  bool pendingLocate = false;

  void locateMe() {
    pendingLocate = true;
    notifyListeners();
  }

  /// Consume the pending locate request; true if there was one.
  bool takeLocate() {
    final pending = pendingLocate;
    pendingLocate = false;
    return pending;
  }

  /// Open a specific spot (map + detail sheet) on Explore.
  void openPlace(int placeId) {
    pendingPlaceId = placeId;
    pendingCategory = null;
    notifyListeners();
  }

  /// Pre-select a category filter on Explore.
  void openCategory(String name) {
    pendingCategory = name;
    pendingPlaceId = null;
    notifyListeners();
  }

  /// Consume the pending place request (call only when fulfilling it).
  int? takePlace() {
    final id = pendingPlaceId;
    pendingPlaceId = null;
    return id;
  }

  /// Consume the pending category request.
  String? takeCategory() {
    final name = pendingCategory;
    pendingCategory = null;
    return name;
  }
}

/// Holds the latest XP / level progression and notifies on every change,
/// so the profile bar climbs the moment a spot is completed — no refetch,
/// the claim response already carries the new totals.
class ProgressSync extends ChangeNotifier {
  ProgressSync._();
  static final ProgressSync instance = ProgressSync._();

  int totalXp = 0;
  int level = 0;
  int xpIntoLevel = 0;
  int xpForNext = 10;
  double levelProgress = 0;
  int completedCount = 0;
  final Set<int> completedPlaceIds = {};
  bool hasData = false;

  /// Apply a `/progress` or `/visit` response payload.
  void apply(Map<String, dynamic> data) {
    totalXp = data['total_xp'] ?? totalXp;
    level = data['level'] ?? level;
    xpIntoLevel = data['xp_into_level'] ?? xpIntoLevel;
    xpForNext = data['xp_for_next_level'] ?? xpForNext;
    levelProgress = (data['level_progress'] ?? levelProgress).toDouble();
    completedCount = data['completed_count'] ?? completedCount;
    final ids = data['completed_place_ids'];
    if (ids is List) {
      completedPlaceIds
        ..clear()
        ..addAll(ids.cast<int>())
        // Spots completed offline and still awaiting sync stay marked —
        // a server refresh must not un-tick them.
        ..addAll(OfflineVisitQueue.instance.pendingPlaceIds);
    }
    // The opaque coin vault (if present) is hashed and stored on-device;
    // the balance itself is never exposed to the app.
    final vault = data['vault'];
    if (vault is String) {
      CoinVault.store(vault);
    }
    hasData = true;
    notifyListeners();
  }

  /// Public poke for out-of-band changes (offline queue marks/unmarks).
  void notify() => notifyListeners();

  /// Reset on logout so the next account starts clean.
  void clear() {
    totalXp = 0;
    level = 0;
    xpIntoLevel = 0;
    xpForNext = 10;
    levelProgress = 0;
    completedCount = 0;
    completedPlaceIds.clear();
    hasData = false;
    CoinVault.clear();
    notifyListeners();
  }
}
