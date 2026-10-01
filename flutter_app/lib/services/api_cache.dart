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
/// load and making every revisit feel immediate.
class ApiCache {
  ApiCache._();
  static final ApiCache instance = ApiCache._();

  static const _prefsPrefix = 'api_cache:';
  final Map<String, _Entry> _mem = {};
  final Set<String> _refreshing = {};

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
  Future<http.Response> Function(Uri uri) fetcher = http.get;

  /// Forgets everything held in memory and puts the real network back. The
  /// instance is a process-wide singleton, so one test's entries would
  /// otherwise answer the next test's gets.
  @visibleForTesting
  void resetForTest() {
    _mem.clear();
    _refreshing.clear();
    _failures.clear();
    fetcher = http.get;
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
  /// (pull-to-refresh). Returns null only when nothing cached AND the
  /// network fails.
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
      final fresh = await _fetch(uri, key, persist);
      return fresh ?? _mem[key]?.body;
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
    final fresh = await _fetch(uri, key, persist);
    return fresh ?? entry?.body;
  }

  void _refreshInBackground(Uri uri, String key, bool persist,
      void Function(String fresh)? onRefresh) {
    if (!_refreshing.add(key)) return; // one in-flight refresh per key
    unawaited(_fetch(uri, key, persist).then((fresh) {
      if (fresh != null) onRefresh?.call(fresh);
    }).whenComplete(() => _refreshing.remove(key)));
  }

  /// The persisted `"<epochMs>|<body>"` copy of [key]; null if absent or
  /// unreadable. Stores nothing, so each caller decides what memory keeps.
  Future<_Entry?> _readDisk(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_prefsPrefix$key');
    final sep = raw?.indexOf('|') ?? -1;
    if (raw == null || sep <= 0) return null;
    final ts = int.tryParse(raw.substring(0, sep));
    if (ts == null) return null;
    return _Entry(DateTime.fromMillisecondsSinceEpoch(ts),
        raw.substring(sep + 1));
  }

  Future<String?> _fetch(Uri uri, String key, bool persist) async {
    try {
      final res = await fetcher(uri);
      if (res.statusCode == 200) {
        _mem[key] = _Entry(DateTime.now(), res.body);
        _failures.remove(key);
        if (persist) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('$_prefsPrefix$key',
              '${DateTime.now().millisecondsSinceEpoch}|${res.body}');
        }
        return res.body;
      }
      _failures[key] = classifyStatus(res.statusCode);
    } catch (e) {
      _failures[key] = classifyError(e);
    }
    return null;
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
    final prefs = await SharedPreferences.getInstance();
    final stale = prefs
        .getKeys()
        .where((k) => k.startsWith(_prefsPrefix) && k.contains(fragment))
        .toList();
    for (final k in stale) {
      await prefs.remove(k);
    }
  }
}

class _Entry {
  final DateTime at;
  final String body;
  _Entry(this.at, this.body);
}
