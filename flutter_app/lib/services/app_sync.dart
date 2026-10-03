import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'coin_vault.dart';
import 'offline_visit_queue.dart';
import 'secure_http.dart' as http; // pinned client: Bearer token + telemetry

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
///
/// [refresh] is the one way to ask the server for it. Explore and Profile
/// each sent their own `GET /progress` on every open, neither knowing the
/// other had just asked, and Explore's pasted the email into the path
/// unencoded.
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

  /// Swappable for tests. In production the pinned client every other call
  /// goes through; `late`, so a test swaps it before it is ever built.
  @visibleForTesting
  late http.Client client = http.pinnedClient;

  /// As ProfileCache's: both tabs paint before this answers, so a slow
  /// network costs freshness, not a blank screen.
  static const _timeout = Duration(seconds: 10);

  /// Running since the last [apply], a refresh's or a visit claim's. A
  /// Stopwatch, not a DateTime: a clock set back would make an old answer
  /// younger than any maxAge, Duration.zero included.
  Stopwatch? _sinceApply;

  /// Whose numbers [_sinceApply] vouches for: set only by a refresh that
  /// applied, cleared by [clear]. A claim cannot set it, as it does not say
  /// whose it is -- and the offline queue's sync or a late claim response
  /// can apply the signed-out account's totals after clear(). Taken as
  /// fresh, Explore skipped the next account's request and copied the old
  /// level and completed spots onto its map.
  String? _freshFor;

  /// Counts every [apply]. A reply to a request sent before a claim
  /// carries the totals from before it, and is dropped.
  int _applies = 0;

  /// The request each account is waiting on.
  final Map<String, Future<Map<String, dynamic>?>> _inFlight = {};

  /// Bumped by [clear]; a reply to a request sent before it is dropped.
  /// `_logOut` clears this before `prefs.clear()`, and in between prefs
  /// still name the account signing out.
  int _generation = 0;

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
    _sinceApply = Stopwatch()..start();
    _applies++;
    notifyListeners();
  }

  /// Asks the server for [email]'s progress and [apply]s it, unless an
  /// answer was applied less than [maxAge] ago — a claim's counts once this
  /// account's own refresh has answered — and then nothing is sent. A
  /// caller arriving while a request for the account is out joins it,
  /// whatever its maxAge — one sent a moment ago is as fresh as a new one.
  ///
  /// Returns the full payload when the request (this caller's or the one it
  /// joined) answered 200 for the account still signed in and no claim was
  /// applied meanwhile; null when nothing was fetched or kept — fresh enough
  /// to skip, failed, or dropped. Not the last payload on a skip: that may
  /// be a claim response of another shape, and keeping one would hold the
  /// raw coin vault in memory for nothing. This object is current either
  /// way, and is what callers read.
  Future<Map<String, dynamic>?> refresh(String email,
      {Duration maxAge = const Duration(seconds: 60)}) {
    final key = email.trim().toLowerCase();
    if (key.isEmpty) return Future.value(null);
    final since = _sinceApply;
    if (since != null && _freshFor == key && since.elapsed < maxAge) {
      return Future.value(null);
    }
    final running = _inFlight[key];
    if (running != null) return running;
    late final Future<Map<String, dynamic>?> flight;
    // A block body, not `=> _inFlight.remove(key)`: that returns this very
    // Future, and whenComplete would wait on itself forever. Removed only if
    // still ours, as clear() may have let a newer request in since.
    flight = _fetch(email, key, _generation, _applies).whenComplete(() {
      if (identical(_inFlight[key], flight)) _inFlight.remove(key);
    });
    return _inFlight[key] = flight;
  }

  Future<Map<String, dynamic>?> _fetch(
      String email, String key, int generation, int applies) async {
    final Map<String, dynamic> data;
    final SharedPreferences prefs;
    try {
      final res = await client
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/users/'
              '${Uri.encodeComponent(email.trim())}/progress'))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body);
      if (body is! Map) return null;
      data = Map<String, dynamic>.from(body);
      // Read once the reply is in: a sign-out may have landed meanwhile.
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      return null; // offline, timed out or garbled: what is held stays
    }
    // Checked and applied with no await between, so a sign-out cannot slip
    // into the gap and have its account's level painted for the next one.
    final signedIn =
        (prefs.getString('user_email') ?? '').trim().toLowerCase();
    if (generation != _generation || signedIn != key) return null;
    // Null, not the payload, for one older than a claim: Profile applies
    // whatever it is handed, and would put the older totals back itself.
    if (applies != _applies) return null;
    try {
      apply(data);
      _freshFor = key;
    } catch (e) {
      // apply() is strictly typed (a non-int id throws). The server did
      // answer, so the payload still goes back: Profile shows it on its own
      // page, and a throw here would escape its unawaited load as a crash.
      if (kDebugMode) debugPrint('ProgressSync: payload not applied: $e');
    }
    return data;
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
    _sinceApply = null;
    _freshFor = null;
    // Cut loose, not cancelled: whoever awaits one gets null, and the next
    // refresh sends its own instead of joining the old account's.
    _inFlight.clear();
    _generation++;
    CoinVault.clear();
    notifyListeners();
  }
}
