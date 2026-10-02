import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'guest_store.dart';
import 'secure_http.dart' as http; // pinned client: Bearer token + telemetry

/// What is known about the traveller's saved spots.
enum SavedSpotsStatus {
  /// Nothing real yet: no answer from the server, no copy on disk. Never
  /// render this as "No saved spots yet" — that is a claim, and unproven.
  unknown,

  /// [SavedSpotsStore.ids] is a real answer: a 200, the copy a 200 left on
  /// disk, or a guest's device list. Empty here IS a fact.
  loaded,

  /// The load failed and there was nothing to fall back on.
  failed,
}

/// The one owner of the saved spot IDs.
///
/// Four pages — Profile (the count), Explore, Saved and the itinerary map —
/// each fetched `/saved-places` on their own and kept nothing, so a single
/// bookmark cost three or four identical GETs. And because the IDs were
/// stored nowhere, an offline Saved page said "No saved spots yet": a network
/// failure shown as a fact about the traveller. Here they are loaded once,
/// kept on disk, and every page reads the same set.
///
/// One prefs key, scoped to the email that wrote it, as in ProfileCache, and
/// written only for the account in prefs `user_email` now: a request still
/// in flight at sign-out answers after `_logOut`'s `prefs.clear()`, and must
/// not put the signed-out account's spots back on a phone just wiped of them.
///
/// A guest has no account to ask: [GuestStore]'s device list is the whole
/// truth, so a guest's load reads it and sends nothing.
class SavedSpotsStore extends ChangeNotifier {
  SavedSpotsStore._();
  static final SavedSpotsStore instance = SavedSpotsStore._();

  static const _prefsKey = 'saved_spots_v1';

  /// As in ProfileCache: the IDs paint from disk first, so a slow network
  /// costs freshness, not a blank grid — no reason to hold a socket for 30 s.
  static const _timeout = Duration(seconds: 10);

  /// Swappable for tests. In production it is the one pinned client every
  /// other call goes through, so the Bearer token and API telemetry still
  /// apply. `late` so it is built on first use: tests swap it first.
  @visibleForTesting
  late http.Client client = http.pinnedClient;

  Set<int> _ids = const {};
  SavedSpotsStatus _status = SavedSpotsStatus.unknown;
  bool _lastLoadFailed = false;
  bool _isGuest = false;

  /// The account (normalised email) the state above belongs to; '' for a
  /// guest, null before any load. A load for anyone else starts from nothing
  /// rather than show them these IDs.
  String? _owner;

  /// One request per account at a time: Explore, Saved and Profile all load
  /// on open, and a bookmark used to make each of them ask again.
  final Map<String, Future<void>> _inFlight = {};

  /// Unmodifiable: every change goes through the store, or the pages drift
  /// apart again.
  Set<int> get ids => _ids;

  SavedSpotsStatus get status => _status;

  /// True when the most recent request failed. With [status] `loaded` it
  /// means [ids] is the copy from disk or from an earlier answer, so the UI
  /// can say it is showing a saved copy rather than pass it off as current.
  bool get lastLoadFailed => _lastLoadFailed;

  /// The last load was for a signed-out traveller.
  bool get isGuest => _isGuest;

  static String _norm(String email) => email.trim().toLowerCase();

  /// Brings [ids] up to date. Signed in: paints the disk copy at once if
  /// nothing is on screen yet, then asks the server. A call while a request
  /// for the same account is running joins it.
  ///
  /// [force] is for a caller that has just changed the saved set on the
  /// server (a guest migration upload): it never joins a request already
  /// running, because one sent before the change cannot speak for after it,
  /// and that older request's reply is dropped.
  Future<void> load({bool force = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final email = (prefs.getString('user_email') ?? '').trim();
    if (email.isEmpty) return _loadGuest(prefs);

    final key = _norm(email);
    // Joined only while the store still belongs to this account. Back on an
    // account whose request is still out after another (or a guest) loaded
    // in between, joining would leave the other's IDs on screen and send
    // nothing: that reply then fails the owner check below. A new request
    // replaces the stale one, whose reply current() drops.
    final running = _inFlight[key];
    if (running != null && !force && _owner == key) return running;

    // The disk copy goes on screen before the request goes out, but only
    // when nothing real is there yet: a copy from disk is never newer than
    // what a 200 already put in memory. Another account's IDs are replaced
    // in the same step, so a listener never sees them on this one's screen.
    final switched = _owner != key;
    if (switched || _status == SavedSpotsStatus.unknown) {
      _owner = key;
      final disk = _stored(prefs, key);
      if (disk != null) {
        _apply(disk, SavedSpotsStatus.loaded, failed: false, guest: false);
      } else if (switched) {
        _apply(const {}, SavedSpotsStatus.unknown, failed: false, guest: false);
      }
    }

    // Shaped like ApiCache._shared: the map entry is both the dedupe and the
    // proof a reply is still wanted. Dropped from the map by [clear] or a
    // forced load, a request still completes for whoever awaits it but
    // changes nothing.
    final flight = Completer<void>();
    _inFlight[key] = flight.future;
    bool current() => identical(_inFlight[key], flight.future);
    flight.complete(_fetch(email, key, current));
    unawaited(
      flight.future.whenComplete(() {
        if (current()) _inFlight.remove(key);
      }),
    );
    return flight.future;
  }

  /// Forgets everything held in memory, for sign-out. Disk needs nothing:
  /// sign-out's `prefs.clear()` takes the entry, and it is scoped to its
  /// email anyway. Requests still out are not cancelled, only forgotten —
  /// their replies are dropped, so the next account starts from unknown.
  void clear() {
    _forget();
    notifyListeners();
  }

  /// Puts the store back as it was at launch, with the real network. It is
  /// a process-wide singleton, so one test's IDs would otherwise answer the
  /// next test's reads.
  @visibleForTesting
  void resetForTest() {
    _forget();
    client = http.pinnedClient;
  }

  void _forget() {
    _ids = const {};
    _status = SavedSpotsStatus.unknown;
    _lastLoadFailed = false;
    _isGuest = false;
    _owner = null;
    _inFlight.clear();
  }

  Future<void> _loadGuest(SharedPreferences prefs) async {
    final ids = await GuestStore.savedPlaceIds();
    // Signed in while the device list was read: the account's load owns the
    // store now, and these guest IDs landing over its answer would leave
    // them on the account's screen (its reply then fails the owner check).
    if ((prefs.getString('user_email') ?? '').trim().isNotEmpty) return;
    _owner = '';
    _apply(ids, SavedSpotsStatus.loaded, failed: false, guest: true);
  }

  Future<void> _fetch(String email, String key, bool Function() current) async {
    Set<int>? fresh;
    try {
      final res = await client
          .get(
            Uri.parse(
              '${ApiConfig.baseUrl}/api/app/users/'
              '${Uri.encodeComponent(email)}/saved-places',
            ),
          )
          .timeout(_timeout);
      if (res.statusCode == 200) fresh = _parseIds(jsonDecode(res.body));
    } catch (e) {
      if (kDebugMode) debugPrint('SavedSpotsStore: load failed: $e');
    }

    final prefs = await SharedPreferences.getInstance();
    // Checked together, with no await between them and the write below: a
    // reply is applied only while its request is still the wanted one AND
    // its account is still the one signed in.
    if (!current() || _owner != key) return;
    if (_norm(prefs.getString('user_email') ?? '') != key) return;

    if (fresh == null) {
      // Keep whatever is known. Only with nothing to show does the failure
      // become the status — never an empty set that reads as "no spots".
      _apply(
        _ids,
        _status == SavedSpotsStatus.loaded
            ? SavedSpotsStatus.loaded
            : SavedSpotsStatus.failed,
        failed: true,
        guest: false,
      );
      return;
    }
    // Started before listeners hear the answer: setString stores in memory
    // at once, so a listener that signs out (prefs.clear()) wipes this entry
    // too, instead of having it land on the phone after the wipe. Future.sync
    // so even a synchronous throw cannot keep the answer off the screen.
    final entry = jsonEncode({
      'email': email,
      'ids': fresh.toList()..sort(),
      'at': DateTime.now().millisecondsSinceEpoch,
    });
    final write = Future.sync(() => prefs.setString(_prefsKey, entry));
    _apply(fresh, SavedSpotsStatus.loaded, failed: false, guest: false);
    try {
      await write;
    } catch (e) {
      // The disk copy is a convenience; the answer is already on screen.
      if (kDebugMode) debugPrint('SavedSpotsStore: write failed: $e');
    }
  }

  /// The endpoint answers `List[int]`. Anything else is a broken reply, not
  /// a partial one: trusting half of it would drop spots the traveller saved.
  static Set<int>? _parseIds(Object? decoded) {
    if (decoded is! List || decoded.any((e) => e is! int)) return null;
    return decoded.cast<int>().toSet();
  }

  /// The stored IDs if the entry belongs to [key], else null.
  static Set<int>? _stored(SharedPreferences prefs, String key) {
    final raw = prefs.getString(_prefsKey);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final owner = decoded['email'];
      if (owner is! String || _norm(owner) != key) return null;
      return _parseIds(decoded['ids']);
    } catch (_) {
      return null; // a damaged entry is no entry; the next 200 replaces it
    }
  }

  /// Sets the state and notifies only if something a page draws changed: a
  /// refresh that brings the same IDs must not rebuild every listening grid.
  void _apply(
    Set<int> ids,
    SavedSpotsStatus status, {
    required bool failed,
    required bool guest,
  }) {
    final changed =
        !setEquals(ids, _ids) ||
        status != _status ||
        failed != _lastLoadFailed ||
        guest != _isGuest;
    if (!changed) return;
    _ids = Set.unmodifiable(ids);
    _status = status;
    _lastLoadFailed = failed;
    _isGuest = guest;
    notifyListeners();
  }
}
