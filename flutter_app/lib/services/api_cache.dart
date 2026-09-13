import 'dart:async';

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

  /// Why the most recent fetch for a URL failed, if it did.
  ///
  /// [get] returns a nullable String, and null meant three different things --
  /// the server said 500, the phone is offline, or nothing was ever cached.
  /// Callers could not tell them apart, so they either skipped the update and
  /// left hours-old data on screen with no staleness marker, or rendered an
  /// empty state that claimed there was no content. This is the missing
  /// third outcome; read it with [failureFor] after a get that came back null
  /// or stale.
  final Map<String, LoadFailure> _failures = {};

  LoadFailure? failureFor(Uri uri) => _failures[uri.toString()];

  /// Cached GET. [persist] survives app restarts; [force] skips the cache
  /// (pull-to-refresh). Returns null only when nothing cached AND the
  /// network fails.
  Future<String?> get(
    Uri uri, {
    Duration ttl = const Duration(minutes: 1),
    bool persist = false,
    bool force = false,
    void Function(String fresh)? onRefresh,
  }) async {
    final key = uri.toString();
    if (force) {
      final fresh = await _fetch(uri, key, persist);
      return fresh ?? _mem[key]?.body;
    }

    var entry = _mem[key];
    if (entry == null && persist) {
      // Cold start: rehydrate from disk so the first paint is instant.
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_prefsPrefix$key');
      final sep = raw?.indexOf('|') ?? -1;
      if (raw != null && sep > 0) {
        final ts = int.tryParse(raw.substring(0, sep));
        if (ts != null) {
          entry = _Entry(DateTime.fromMillisecondsSinceEpoch(ts),
              raw.substring(sep + 1));
          _mem[key] = entry;
        }
      }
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
    if (!_refreshing.add(key)) return; // one in-flight refresh per URL
    unawaited(_fetch(uri, key, persist).then((fresh) {
      if (fresh != null) onRefresh?.call(fresh);
    }).whenComplete(() => _refreshing.remove(key)));
  }

  Future<String?> _fetch(Uri uri, String key, bool persist) async {
    try {
      final res = await http.get(uri);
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

  /// Drop every entry whose URL contains [fragment] (memory + disk) — call
  /// after a mutation so the next read is guaranteed fresh.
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
