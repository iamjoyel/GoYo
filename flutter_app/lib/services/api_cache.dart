import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import 'load_state.dart';
import 'secure_http.dart' as http; // pinned client + per-request deadline

/// Client-side GET cache: TTL + stale-while-revalidate.
///
/// [get] answers from the freshest known copy (memory first, then disk for
/// persisted entries) and only blocks on the network when nothing is cached.
/// Entries past half their TTL trigger a background refresh whose result is
/// delivered through `onRefresh`, so hot screens (home feed, Top Places,
/// saved itineraries) paint instantly and update in place — cutting server
/// load and making every revisit feel immediate. Refetching a copy that came
/// with an ETag sends the tag back, so an unchanged answer costs a bodiless
/// 304 rather than the whole body again.
class ApiCache {
  ApiCache._();
  static final ApiCache instance = ApiCache._();

  static const _prefsPrefix = 'api_cache:';

  /// The persisted body's ETag lives under its own key so the
  /// `"<epochMs>|<body>"` format, and every entry written before ETags, reads
  /// exactly as before: an entry without a tag is just fetched in full.
  static const _etagPrefix = 'api_etag:';
  final Map<String, _Entry> _mem = {};
  final Set<String> _refreshing = {};

  /// The request each key is waiting on. Only background refreshes were
  /// deduplicated, so two screens asking for one expired entry at once each
  /// downloaded it.
  final Map<String, Future<_Answer?>> _inFlight = {};

  /// Why the most recent fetch for a URL (or its cacheKey) failed, if it did.
  ///
  /// [get] returns a nullable String, and null meant three different things --
  /// the server said 500, the phone is offline, or nothing was ever cached.
  /// Callers could not tell them apart, so they either skipped the update and
  /// left hours-old data on screen with no staleness marker, or rendered an
  /// empty state that claimed there was no content. This is the missing
  /// third outcome; read it with [failureFor] after a get that came back null
  /// or stale.
  final Map<String, LoadFailure> _failures = {};

  LoadFailure? failureFor(Uri uri, {String? cacheKey}) =>
      _failures[cacheKey ?? uri.toString()];

  /// The one network call behind every fetch. A field because the pinned
  /// client is a top-level final nothing outside secure_http can replace, and
  /// without a seam the TTL and offline fallback had no tests at all.
  @visibleForTesting
  Future<http.Response> Function(Uri uri, {Map<String, String>? headers})
      fetcher = http.get;

  /// Forgets everything held in memory and puts the real network back. The
  /// instance is a process-wide singleton, so one test's entries would
  /// otherwise answer the next test's gets.
  @visibleForTesting
  void resetForTest() {
    clearMemory();
    fetcher = http.get;
  }

  /// Forgets every answer, ETag and failure held in memory, and every
  /// request in flight, whose answers will now be stored nowhere. For
  /// sign-out: its `prefs.clear()` wipes the disk copies, but the previous
  /// account's answers stayed readable here for the rest of the process.
  void clearMemory() {
    _mem.clear();
    _refreshing.clear();
    _failures.clear();
    _inFlight.clear();
  }

  /// The last answer stored under [key] (a URL, or the cacheKey it was stored
  /// under), from memory or disk, if it is younger than [maxAge]; else null.
  /// Never touches the network.
  ///
  /// For painting before a request can even be built: Home's feed URL needs a
  /// location fix, up to 5 s, before it exists, and a stale feed on screen
  /// under the offline banner beats a skeleton. 14 days because the copy is
  /// replaced the moment the real fetch lands; the limit only stops a feed
  /// from another season posing as today's.
  Future<String?> peek(String key,
      {Duration maxAge = const Duration(days: 14)}) async {
    final entry = _mem[key] ?? await _readDisk(key);
    if (entry == null || DateTime.now().difference(entry.at) > maxAge) {
      return null;
    }
    // Only an accepted copy is remembered: a rejected one left in memory was
    // handed back by the next offline get as if peek had approved it. ??=
    // because a fetch may have landed a fresher entry while prefs loaded.
    return (_mem[key] ??= entry).body;
  }

  /// Cached GET. [persist] survives app restarts; [force] skips the cache
  /// (pull-to-refresh) but joins a request for the key already in flight,
  /// which is as fresh as a new one would be. Returns null only when nothing
  /// cached AND the network fails.
  ///
  /// [cacheKey] names the entry when the URL is the wrong identity for it.
  /// Home's feed URL carries lat/lon to two decimals, so keyed by URL it
  /// missed whenever the traveller moved about a kilometre and left a
  /// permanent prefs entry per cell. The request still goes to [uri]; memory,
  /// disk and [failureFor] use the key.
  Future<String?> get(
    Uri uri, {
    Duration ttl = const Duration(minutes: 1),
    bool persist = false,
    bool force = false,
    void Function(String fresh)? onRefresh,
    String? cacheKey,
  }) async {
    final key = cacheKey ?? uri.toString();
    if (force) {
      final fresh = await _shared(uri, key, persist);
      return fresh?.body ?? _mem[key]?.body;
    }

    var entry = _mem[key];
    if (entry == null && persist) {
      // Cold start: rehydrate from disk so the first paint is instant.
      entry = await _readDisk(key);
      if (entry != null) _mem[key] = entry;
    }

    final age = entry == null ? null : DateTime.now().difference(entry.at);
    if (entry != null && age! < ttl) {
      if (age > ttl ~/ 2) _refreshInBackground(uri, key, persist, onRefresh);
      return entry.body;
    }
    // Expired or missing: fetch now, fall back to the stale copy offline.
    final fresh = await _shared(uri, key, persist);
    return fresh?.body ?? entry?.body;
  }

  void _refreshInBackground(Uri uri, String key, bool persist,
      void Function(String fresh)? onRefresh) {
    if (!_refreshing.add(key)) return; // one in-flight refresh per key
    unawaited(_shared(uri, key, persist).then((fresh) {
      // A 304 changed nothing, so there is nothing to repaint.
      if (fresh != null && fresh.changed) onRefresh?.call(fresh.body);
    }).whenComplete(() => _refreshing.remove(key)));
  }

  /// [_fetch] for [key], joined by every get that needs the network while it
  /// runs.
  Future<_Answer?> _shared(Uri uri, String key, bool persist) {
    final running = _inFlight[key];
    if (running != null) return running;
    final flight = Completer<_Answer?>();
    _inFlight[key] = flight.future;
    // Dropped from the map by clearMemory or invalidate, a request still
    // answers the callers already waiting on it but stores nothing: sign-out
    // must not get the previous account's answer back, nor a mutation the
    // copy from before it.
    bool current() => identical(_inFlight[key], flight.future);
    flight.complete(_fetch(uri, key, persist, current));
    unawaited(flight.future.whenComplete(() {
      if (current()) _inFlight.remove(key);
    }));
    return flight.future;
  }

  /// The persisted `"<epochMs>|<body>"` copy of [key], with its ETag if one
  /// was stored; null if absent or unreadable. Stores nothing, so each caller
  /// decides what memory keeps.
  Future<_Entry?> _readDisk(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_prefsPrefix$key');
    final sep = raw?.indexOf('|') ?? -1;
    if (raw == null || sep <= 0) return null;
    final ts = int.tryParse(raw.substring(0, sep));
    if (ts == null) return null;
    return _Entry(DateTime.fromMillisecondsSinceEpoch(ts),
        raw.substring(sep + 1), prefs.getString('$_etagPrefix$key'));
  }

  Future<_Answer?> _fetch(
      Uri uri, String key, bool persist, bool Function() current) async {
    try {
      // The copy a 304 would vouch for: its tag goes with the request.
      final held = _mem[key] ?? (persist ? await _readDisk(key) : null);
      final tag = held?.etag;
      final res = await fetcher(uri,
          headers: tag == null ? null : {'If-None-Match': tag});
      final changed = res.statusCode == 200;
      // A 304 with nothing held cannot be answered; it falls through to a
      // failure like any other unexpected status.
      if (changed || (res.statusCode == 304 && held != null)) {
        final body = changed ? res.body : held!.body;
        if (current()) {
          await _store(
              key,
              _Entry(DateTime.now(), body,
                  changed ? res.headers['etag'] : held!.etag),
              persist);
        }
        return (body: body, changed: changed);
      }
      if (current()) _failures[key] = classifyStatus(res.statusCode);
    } catch (e) {
      if (current()) _failures[key] = classifyError(e);
    }
    return null;
  }

  /// Holds [entry] in memory and, for [persist], on disk.
  Future<void> _store(String key, _Entry entry, bool persist) async {
    _mem[key] = entry;
    _failures.remove(key);
    if (!persist) return;
    final prefs = await SharedPreferences.getInstance();
    final tagKey = '$_etagPrefix$key';
    final tag = entry.etag;
    // A tag that no longer matches goes before the body is replaced and the
    // new one only after it: a process killed between the writes leaves a
    // body with no tag, fetched in full next time, never a body under another
    // body's tag for a 304 to vouch for.
    if (prefs.getString(tagKey) != tag) await prefs.remove(tagKey);
    await prefs.setString('$_prefsPrefix$key',
        '${entry.at.millisecondsSinceEpoch}|${entry.body}');
    if (tag != null && prefs.getString(tagKey) != tag) {
      await prefs.setString(tagKey, tag);
    }
  }

  /// Drop every entry whose key (its URL, or its cacheKey) contains
  /// [fragment] (memory + disk) — call after a mutation so the next read is
  /// guaranteed fresh.
  ///
  /// It matches the key, so an entry stored under a cacheKey goes only for a
  /// fragment of that cacheKey: `invalidate('/api/app/home')` leaves
  /// `home:<email>` alone, and a mutation that must refresh it names it.
  Future<void> invalidate(String fragment) async {
    _mem.removeWhere((k, _) => k.contains(fragment));
    // A request already running was sent before the mutation: the next get
    // must not join it, nor its answer land over the drop.
    _inFlight.removeWhere((k, _) => k.contains(fragment));
    final prefs = await SharedPreferences.getInstance();
    // The tags go too, or a 304 could vouch for a body the mutation changed.
    final stale = prefs
        .getKeys()
        .where((k) =>
            (k.startsWith(_prefsPrefix) || k.startsWith(_etagPrefix)) &&
            k.contains(fragment))
        .toList();
    for (final k in stale) {
      await prefs.remove(k);
    }
  }
}

class _Entry {
  final DateTime at;
  final String body;
  final String? etag;
  _Entry(this.at, this.body, [this.etag]);
}

/// What a fetch came back with; [changed] is false for a 304.
typedef _Answer = ({String body, bool changed});
