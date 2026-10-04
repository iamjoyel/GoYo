import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'guest_store.dart';
import 'load_state.dart';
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
///
/// [save], [unsave] and [clearAll] show the change at once and take it back
/// if the server refuses it. Explore and the place sheet used to fill the
/// bookmark and then ignore a non-200 or a throw, so it showed a state the
/// server never took; the standalone sheet dropped a guest's save outright.
/// Each change waits in [_changes] until it is answered and replays on top
/// of [_confirmed], in the order the taps were made: a refused one drops
/// out and the rest stand. That one rule settles every race: a late reply
/// to an older tap, a clear against the saves after it, a load sent before
/// the tap.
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

  /// How long a page opening may take the last answer as current, rather
  /// than ask again: Profile, then Saved, then a trip's route map, opened
  /// within seconds of each other, each sent its own GET.
  static const fresh = Duration(seconds: 30);

  /// When the server last answered 200 for [_answeredFor], for [load]'s
  /// maxAge. A stopwatch, not a timestamp: a clock set back is not fresh.
  Stopwatch? _answeredAt;
  String? _answeredFor;

  /// What the server is known to hold: the last answer (or its disk copy)
  /// with every accepted change folded in. [ids] is this with [_changes]
  /// replayed on top. Only this goes to disk, never a change still out.
  Set<int> _confirmed = const {};

  /// Changes on screen whose reply, or an older change's reply, is still
  /// out — oldest first. An accepted one folds into [_confirmed] only once
  /// everything before it has answered, so replies landing out of order
  /// still fold in the order the taps were made.
  final List<_Change> _changes = [];

  /// Numbers every change in tap order. [_touchedAt] and [_clearedAt] hold
  /// the number of the last ACCEPTED change per spot (and of the last
  /// accepted clear), stamped as it folds into [_confirmed]: a load reply
  /// may predate those, so for them [_confirmed] wins. Stamped at the tap
  /// instead, a refused change still overrode the reply, and the fallback
  /// (an unmeasured empty set, or a stale disk copy) went to disk as fresh.
  int _seq = 0;
  final Map<int, int> _touchedAt = {};
  int _clearedAt = 0;

  /// A guest's loads and changes, one at a time. Each GuestStore call reads
  /// the list and writes it back, and a load reads it to start from: two in
  /// the same turn side by side, the later read painted over the earlier
  /// tap, on screen or on the device.
  Future<void> _guestQueue = Future.value();

  /// Unmodifiable: every change goes through the store, or the pages drift
  /// apart again.
  Set<int> get ids => _ids;

  /// What the server is known to hold, without the changes still out. For a
  /// page that drops state of its own for a spot no longer saved: pruned
  /// against [ids] alone, a refused unsave took the spot's state with it
  /// while the spot itself came back.
  Set<int> get confirmedIds => UnmodifiableSetView(_confirmed);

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
  ///
  /// [maxAge]: sends nothing when this account's last answer is younger.
  /// Zero (always ask) by default; a page opening passes [fresh].
  Future<void> load({bool force = false, Duration maxAge = Duration.zero}) async {
    final prefs = await SharedPreferences.getInstance();
    final email = (prefs.getString('user_email') ?? '').trim();
    if (email.isEmpty) return _asGuest(() => _loadGuest(prefs));

    final key = _norm(email);
    final answered = _answeredAt;
    if (!force &&
        _owner == key &&
        _answeredFor == key &&
        answered != null &&
        answered.elapsed < maxAge) {
      return;
    }
    // Joined only while the store still belongs to this account. Back on an
    // account whose request is still out after another (or a guest) loaded
    // in between, joining would leave the other's IDs on screen and send
    // nothing: that reply then fails the owner check below. A new request
    // replaces the stale one, whose reply current() drops.
    final running = _inFlight[key];
    if (running != null && !force && _owner == key) return running;

    _claim(prefs, key);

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

  /// Saves [placeId]: on screen at once, taken back if the server refuses.
  /// The outcome lets the caller say "Couldn't save that spot".
  Future<LoadOutcome> save(int placeId) => _change(_Change.save(placeId));

  /// Unsaves [placeId]: gone at once, back if the server refuses.
  Future<LoadOutcome> unsave(int placeId) => _change(_Change.unsave(placeId));

  /// Empties the saved set at once; refused, the previous set comes back
  /// (with any tap made since replayed on top).
  Future<LoadOutcome> clearAll() => _change(_Change.clear());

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
    _guestQueue = Future.value();
  }

  void _forget() {
    _ids = const {};
    _confirmed = const {};
    _status = SavedSpotsStatus.unknown;
    _lastLoadFailed = false;
    _isGuest = false;
    _owner = null;
    _inFlight.clear();
    _answeredAt = null;
    _answeredFor = null;
    _forgetChanges();
  }

  /// Changes still out are forgotten, not cancelled: their replies find
  /// themselves gone from [_changes] and change nothing.
  void _forgetChanges() {
    _changes.clear();
    _touchedAt.clear();
    _clearedAt = 0;
  }

  /// Hands the store to [key]. The previous owner's changes go with it, so
  /// a refusal landing later is never rolled back into this one's set.
  void _own(String key) {
    if (_owner == key) return;
    _owner = key;
    _forgetChanges();
  }

  /// The disk copy goes on screen before a request goes out, but only when
  /// nothing real is there yet: a copy from disk is never newer than what a
  /// 200 already put in memory. Another account's IDs are replaced in the
  /// same step, so a listener never sees them on this one's screen.
  void _claim(SharedPreferences prefs, String key) {
    final switched = _owner != key;
    if (!switched && _status != SavedSpotsStatus.unknown) return;
    _own(key);
    final disk = _stored(prefs, key);
    if (disk != null) {
      _apply(disk, SavedSpotsStatus.loaded, failed: false, guest: false);
    } else if (switched) {
      _apply(const {}, SavedSpotsStatus.unknown, failed: false, guest: false);
    }
  }

  /// Runs [op] after every guest load and change queued before it.
  Future<T> _asGuest<T>(Future<T> Function() op) {
    final run = _guestQueue.then((_) => op());
    _guestQueue = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// Only ever run inside [_asGuest], so no tap is half-written as it reads.
  Future<void> _loadGuest(SharedPreferences prefs) async {
    final ids = await GuestStore.savedPlaceIds();
    // Signed in while the device list was read: the account's load owns the
    // store now, and these guest IDs landing over its answer would leave
    // them on the account's screen (its reply then fails the owner check).
    if ((prefs.getString('user_email') ?? '').trim().isNotEmpty) return;
    _own('');
    _apply(ids, SavedSpotsStatus.loaded, failed: false, guest: true);
  }

  Future<LoadOutcome> _change(_Change change) async {
    final prefs = await SharedPreferences.getInstance();
    final email = (prefs.getString('user_email') ?? '').trim();
    if (email.isEmpty) return _asGuest(() => _changeAsGuest(change, prefs));

    final key = _norm(email);
    _claim(prefs, key);
    // Nothing to change: the endpoints are idempotent ("already_saved",
    // "not_found"), so a request could only cost a round trip.
    if (change.isNoOp(_ids, measured: _status == SavedSpotsStatus.loaded)) {
      return const LoadOutcome.ok();
    }

    change.seq = ++_seq;
    final id = change.id;
    _changes.add(change);
    _apply(_confirmed, _status, failed: _lastLoadFailed, guest: false);

    LoadFailure? failure;
    try {
      final uri = Uri.parse(
        '${ApiConfig.baseUrl}/api/app/users/'
        '${Uri.encodeComponent(email)}/saved-places/${id ?? 'clear'}',
      );
      final res = await (change.saved ? client.post(uri) : client.delete(uri))
          .timeout(_timeout);
      if (res.statusCode != 200) failure = classifyStatus(res.statusCode);
    } catch (e) {
      failure = classifyError(e);
      if (kDebugMode) debugPrint('SavedSpotsStore: change failed: $e');
    }
    final outcome = failure == null
        ? const LoadOutcome.ok()
        : LoadOutcome.failed(failure);

    final fresh = await SharedPreferences.getInstance();
    // As in _fetch, checked together with no await before the write: gone
    // from [_changes] means the store was cleared or changed hands since,
    // and the reply belongs to nobody on screen now.
    if (!_changes.contains(change) || _owner != key) return outcome;
    if (_norm(fresh.getString('user_email') ?? '') != key) {
      // Signed out (or switched) without the store being cleared: every
      // change still queued is the old session's. Left there, one never
      // answered for replayed forever, and each accepted change behind it
      // waited to fold in and never reached disk.
      //
      // The changes and the requests go, but not the stamps of changes
      // already folded in: should the same account come back before the
      // store is cleared, a load sent before those changes must still lose
      // to them, or an old answer put an unsaved spot back (and dropped a
      // saved one). The requests go too, so that account's next load is a
      // fresh one rather than a join of one sent before.
      _changes.clear();
      _inFlight.remove(key);
      return outcome;
    }

    if (failure == null) {
      change.accepted = true;
      // A guest save the sign-in migration could not hand over stays on the
      // device and is retried on a later launch. Left there, it would
      // re-save a spot the traveller has since unsaved (or cleared) on the
      // account; the choice they made signed in wins. Best effort: the
      // account already took the change.
      unawaited((id == null
              ? GuestStore.clearSavedPlaces()
              : GuestStore.removeSavedPlace(id))
          .catchError((Object _) {}));
    } else {
      _changes.remove(change); // the rollback: the replay no longer has it
    }
    var confirmed = _confirmed;
    while (_changes.isNotEmpty && _changes.first.accepted) {
      final done = _changes.removeAt(0);
      confirmed = done.applyTo(confirmed);
      final doneId = done.id;
      if (doneId == null) {
        _clearedAt = done.seq;
      } else {
        _touchedAt[doneId] = done.seq;
      }
    }
    // Only a set that began as a real answer goes to disk: on top of
    // nothing (unknown, or a failed first load) it is a fragment, and on
    // the next cold start it would paint as the whole list.
    final write =
        _status == SavedSpotsStatus.loaded && !setEquals(confirmed, _confirmed)
        ? _write(fresh, email, confirmed)
        : null;
    _apply(confirmed, _status, failed: _lastLoadFailed, guest: false);
    await write;
    return outcome;
  }

  /// A guest's change is the device list's: nothing to refuse it, so it is
  /// always ok.
  Future<LoadOutcome> _changeAsGuest(
    _Change change,
    SharedPreferences prefs,
  ) async {
    // Before any guest load (the standalone place sheet), start from the
    // device list, never from an empty set that would hide the rest. Called
    // directly: this already runs in the guest queue, and queueing it
    // again would wait on itself.
    if (_owner != '') await _loadGuest(prefs);
    // Signed in meanwhile: the account owns the store now.
    if (_owner != '') return const LoadOutcome.ok();
    if (change.isNoOp(_ids, measured: true)) return const LoadOutcome.ok();

    _apply(
      change.applyTo(_confirmed),
      SavedSpotsStatus.loaded,
      failed: false,
      guest: true,
    );
    // A listener that reloads now is queued behind this write, so it cannot
    // paint the device list from before the tap.
    try {
      await change.writeToDevice();
    } catch (e) {
      if (kDebugMode) debugPrint('SavedSpotsStore: guest write failed: $e');
    }
    return const LoadOutcome.ok();
  }

  Future<void> _fetch(String email, String key, bool Function() current) async {
    // The reply cannot speak for any change still unanswered as this GET
    // leaves, nor any after: the server may read the list before it commits
    // a save whose POST went out first. So "since" is one below the oldest.
    final unanswered = _changes.where((c) => !c.accepted);
    final since = unanswered.isEmpty ? _seq : unanswered.first.seq - 1;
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
        _confirmed,
        _status == SavedSpotsStatus.loaded
            ? SavedSpotsStatus.loaded
            : SavedSpotsStatus.failed,
        failed: true,
        guest: false,
      );
      return;
    }
    final confirmed = _merge(fresh, since);
    _answeredFor = key;
    _answeredAt = Stopwatch()..start();
    // Started before listeners hear the answer: setString stores in memory
    // at once, so a listener that signs out (prefs.clear()) wipes this entry
    // too, instead of having it land on the phone after the wipe.
    final write = _write(prefs, email, confirmed);
    _apply(confirmed, SavedSpotsStatus.loaded, failed: false, guest: false);
    await write;
  }

  /// [reply] brought up to the changes accepted after [since]. For a spot
  /// such a change touched, [_confirmed] is newer than the reply; an
  /// accepted clear outdates all of it. Without this, a GET sent just before
  /// a save and answered just after took the new bookmark away again. A
  /// change still out needs nothing here (it replays on top), and a refused
  /// one leaves the reply's answer standing.
  Set<int> _merge(Set<int> reply, int since) {
    if (_clearedAt > since) return _confirmed;
    bool changedSince(int id) => (_touchedAt[id] ?? 0) > since;
    return {
      for (final id in reply)
        if (!changedSince(id)) id,
      for (final id in _confirmed)
        if (changedSince(id)) id,
    };
  }

  /// An async body runs up to its first await at once, so setString has
  /// stored in memory before the caller notifies anyone, and a synchronous
  /// throw lands in the catch instead of keeping the answer off the screen.
  Future<void> _write(
    SharedPreferences prefs,
    String email,
    Set<int> ids,
  ) async {
    try {
      await prefs.setString(
        _prefsKey,
        jsonEncode({
          'email': email,
          'ids': ids.toList()..sort(),
          'at': DateTime.now().millisecondsSinceEpoch,
        }),
      );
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
  /// [confirmed] is the server's set; what shows is it with [_changes]
  /// replayed on top.
  void _apply(
    Set<int> confirmed,
    SavedSpotsStatus status, {
    required bool failed,
    required bool guest,
  }) {
    // An accepted change folding in moves [confirmedIds] while [ids] stays
    // as the tap left it; a page pruning its own state against what the
    // server holds has to hear that too.
    final confirmedMoved = !setEquals(confirmed, _confirmed);
    _confirmed = confirmed;
    var ids = confirmed;
    for (final change in _changes) {
      ids = change.applyTo(ids);
    }
    final changed =
        confirmedMoved ||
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

/// One tap on a bookmark (or Clear all), on screen before it is answered.
class _Change {
  _Change.save(int this.id) : saved = true;
  _Change.unsave(int this.id) : saved = false;
  _Change.clear() : id = null, saved = false;

  /// The spot, or null for every spot.
  final int? id;
  final bool saved;

  /// Set when the server took it; it folds into the confirmed set once
  /// every older change has answered.
  bool accepted = false;

  late final int seq;

  /// [measured]: [ids] rests on a real answer, so an absence in it is a
  /// fact. Before one, a spot missing from the screen may still be saved on
  /// the server, so an unsave (or a clear) is sent anyway.
  bool isNoOp(Set<int> ids, {required bool measured}) {
    final id = this.id;
    if (id == null) return measured && ids.isEmpty;
    // Shown as saved is saved, or on its way: a second save adds nothing.
    if (saved) return ids.contains(id);
    return measured && !ids.contains(id);
  }

  /// Never mutates [ids]: the confirmed set and every replay share them.
  Set<int> applyTo(Set<int> ids) {
    final id = this.id;
    if (id == null) return const {};
    return saved ? {...ids, id} : ({...ids}..remove(id));
  }

  Future<void> writeToDevice() {
    final id = this.id;
    if (id == null) return GuestStore.clearSavedPlaces();
    return saved
        ? GuestStore.addSavedPlace(id)
        : GuestStore.removeSavedPlace(id);
  }
}
