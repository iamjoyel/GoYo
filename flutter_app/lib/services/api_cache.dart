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
  /// exactly as before: an entry without a tag is just fetched in full. The
  /// value is `"<etag> <url>"` (neither may contain a space): a tag vouches
  /// only for the URL that issued it.
  static const _etagPrefix = 'api_etag:';

  /// How long an unchanged answer to a get with no TTL keeps the disk stamp
  /// it was written with rather than being written again just to restamp
  /// it. Home's bell polls every 30 s with no TTL, and on Android each prefs
  /// write rewrites the whole prefs file, the places list and the feed with
  /// it. With no TTL [get] never reads the stamp as fresh, so it only feeds
  /// [peek]'s 14-day limit and ten minutes of lag costs nothing; unbounded,
  /// a body unchanged for weeks would keep its first stamp and [peek] would
  /// refuse a copy confirmed a minute ago.
  ///
  /// An entry with a TTL is restamped on every answer: after a cold start
  /// its stamp decides whether the copy paints at once, and one lagging
  /// behind the last 304 turned that paint into a wait on the network.
  static const _rewriteUnchangedAfter = Duration(minutes: 10);

  final Map<String, _Entry> _mem = {};
  final Set<String> _refreshing = {};

  /// The stamp this process last wrote under each persisted key. Its body
  /// and tag are not kept: [_store] compares what the prefs hold now, so a
  /// wipe it was never told of (sign-out's `prefs.clear()`) cannot make it
  /// skip a write, and no second copy of a large body sits in memory.
  final Map<String, DateTime> _writtenAt = {};

  /// The request each key is waiting on. Only background refreshes were
  /// deduplicated, so two screens asking for one expired entry at once each
  /// downloaded it.
  final Map<String, _Flight> _inFlight = {};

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

  /// The prefs every disk write goes through. A field so a test can hold a
  /// write while an invalidate or a sign-out lands: the gap in which a
  /// detached request could write its stale body back.
  @visibleForTesting
  Future<SharedPreferences> Function() prefsForWrites =
      SharedPreferences.getInstance;

  /// The clock every stamp is read from. A seam so a test can step past
  /// [_rewriteUnchangedAfter], or age an entry, without waiting for it.
  @visibleForTesting
  DateTime Function() now = DateTime.now;

  /// Forgets everything held in memory and puts the real network back. The
  /// instance is a process-wide singleton, so one test's entries would
  /// otherwise answer the next test's gets.
  @visibleForTesting
  void resetForTest() {
    clearMemory();
    fetcher = http.get;
    prefsForWrites = SharedPreferences.getInstance;
    now = DateTime.now;
  }

  /// Forgets every answer, ETag and failure held in memory, and cuts every
  /// request in flight loose (see [_detachWhere]). For sign-out: its
  /// `prefs.clear()` wipes the disk copies, but the previous account's
  /// answers stayed readable here for the rest of the process.
  void clearMemory() {
    _mem.clear();
    _refreshing.clear();
    _failures.clear();
    _writtenAt.clear();
    _detachWhere((_) => true);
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
    if (entry == null || now().difference(entry.at) > maxAge) {
      return null;
    }
    // Only an accepted copy is remembered: a rejected one left in memory was
    // handed back by the next offline get as if peek had approved it. ??=
    // because a fetch may have landed a fresher entry while prefs loaded.
    return (_mem[key] ??= entry).body;
  }

  /// Cached GET. [persist] survives app restarts; [force] skips the cache
  /// (pull-to-refresh) and any request for the key already in flight.
  /// Returns null only when nothing cached AND the network fails.
  ///
  /// [cacheKey] names the entry when the URL is the wrong identity for it.
  /// Home's feed URL carries lat/lon to two decimals, so keyed by URL it
  /// missed whenever the traveller moved about a kilometre and left a
  /// permanent prefs entry per cell. The request still goes to [uri]; memory,
  /// disk and [failureFor] use the key.
  ///
  /// [onExpired] is handed the copy that is past its [ttl], to show while the
  /// network is asked. Not for a [force]d get, which wants only a new answer.
  Future<String?> get(
    Uri uri, {
    Duration ttl = const Duration(minutes: 1),
    bool persist = false,
    bool force = false,
    void Function(String fresh)? onRefresh,
    void Function(String expired)? onExpired,
    String? cacheKey,
  }) async {
    final key = cacheKey ?? uri.toString();
    if (force) {
      // A forced get is how a caller refetches after a mutation (Explore's
      // submitted spot, a rating). Joining a request sent before the
      // mutation handed back, and stored as fresh, the list from before it.
      _detachWhere((k) => k == key);
      final fresh = await _shared(uri, key, persist, ttl).done.future;
      return fresh?.body ?? _mem[key]?.body;
    }

    var entry = _mem[key];
    if (entry == null && persist) {
      // Cold start: rehydrate from disk so the first paint is instant.
      entry = await _readDisk(key);
      if (entry != null) _mem[key] = entry;
    }

    final age = entry == null ? null : now().difference(entry.at);
    // A stamp in the future (the clock was set back) is no proof of
    // anything: read as fresh, it held off every get, even with no TTL,
    // until the clock caught up.
    if (entry != null && !age!.isNegative && age < ttl) {
      if (age > ttl ~/ 2) {
        _refreshInBackground(uri, key, persist, ttl, onRefresh);
      }
      return entry.body;
    }
    if (entry != null && onExpired != null) {
      try {
        onExpired(entry.body);
      } catch (_) {
        // An unreadable copy must not stop the fetch that replaces it.
      }
    }
    // Expired or missing: fetch now, fall back to the stale copy offline.
    final fresh = await _shared(uri, key, persist, ttl).done.future;
    return fresh?.body ?? entry?.body;
  }

  void _refreshInBackground(Uri uri, String key, bool persist, Duration ttl,
      void Function(String fresh)? onRefresh) {
    if (!_refreshing.add(key)) return; // one in-flight refresh per key
    final flight = _shared(uri, key, persist, ttl);
    unawaited(flight.done.future.then((fresh) {
      // A 304 changed nothing, so there is nothing to repaint; a detached
      // request's body is no longer the page's to show.
      if (fresh != null && fresh.changed && !flight.detached) {
        onRefresh?.call(fresh.body);
      }
    }).whenComplete(() => _refreshing.remove(key)));
  }

  /// [_fetch] for [key], joined by every get that needs the network while it
  /// runs.
  ///
  /// A joined flight keeps the [ttl] of the get that started it, so that
  /// get alone decides whether the disk stamp may lag. No key is asked for
  /// both with and without a TTL today: `notifs:` only without, and
  /// `app-updates` with ten minutes.
  _Flight _shared(Uri uri, String key, bool persist, Duration ttl) {
    final running = _inFlight[key];
    if (running != null) return running;
    final flight = _inFlight[key] = _Flight(ttl == Duration.zero);
    flight.done.complete(_fetch(uri, key, persist, flight));
    unawaited(flight.done.future.whenComplete(() {
      if (identical(_inFlight[key], flight)) _inFlight.remove(key);
    }));
    return flight;
  }

  /// Cuts the requests for keys that [matches] loose. Callers already
  /// waiting still get their answers, but nothing they bring back is stored
  /// or handed to an onRefresh, and the next get starts its own request:
  /// sign-out must not get the previous account's answer back, nor a
  /// mutation the copy from before it.
  void _detachWhere(bool Function(String key) matches) {
    _inFlight.removeWhere((key, flight) {
      if (!matches(key)) return false;
      flight.detached = true;
      return true;
    });
  }

  /// The persisted `"<epochMs>|<body>"` copy of [key], with its ETag and the
  /// URL that issued it if one was stored; null if absent or unreadable.
  /// Stores nothing, so each caller decides what memory keeps.
  Future<_Entry?> _readDisk(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_prefsPrefix$key');
    final sep = raw?.indexOf('|') ?? -1;
    if (raw == null || sep <= 0) return null;
    final ts = int.tryParse(raw.substring(0, sep));
    if (ts == null) return null;
    final tagged = prefs.getString('$_etagPrefix$key') ?? '';
    final cut = tagged.lastIndexOf(' ');
    return _Entry(
        DateTime.fromMillisecondsSinceEpoch(ts),
        raw.substring(sep + 1),
        cut > 0 ? tagged.substring(0, cut) : null,
        cut > 0 ? Uri.tryParse(tagged.substring(cut + 1)) : null);
  }

  Future<_Answer?> _fetch(
      Uri uri, String key, bool persist, _Flight flight) async {
    try {
      // The copy a 304 would vouch for. Its tag goes only to the URL that
      // issued it: under a cacheKey shared by several URLs (Home's lat/lon),
      // another URL's 304 would hand back the wrong place's body.
      final held = _mem[key] ?? (persist ? await _readDisk(key) : null);
      final tag = held != null && held.uri == uri ? held.etag : null;
      final res = await fetcher(uri,
          headers: tag == null ? null : {'If-None-Match': tag});
      final changed = res.statusCode == 200;
      // A 304 to a request that sent no tag vouches for nothing; it falls
      // through to a failure like any other unexpected status.
      if (changed || (res.statusCode == 304 && tag != null)) {
        final body = changed ? res.body : held!.body;
        await _store(
            key,
            _Entry(now(), body,
                changed ? res.headers['etag'] : tag, uri),
            persist,
            flight);
        return (body: body, changed: changed);
      }
      if (!flight.detached) _failures[key] = classifyStatus(res.statusCode);
    } catch (e) {
      if (!flight.detached) _failures[key] = classifyError(e);
    }
    return null;
  }

  /// Holds [entry] in memory and, for [persist], on disk, unless [flight]
  /// was cut loose first.
  Future<void> _store(
      String key, _Entry entry, bool persist, _Flight flight) async {
    if (flight.detached) return;
    _mem[key] = entry;
    _failures.remove(key);
    if (!persist) return;
    final prefs = await prefsForWrites();
    final tagKey = '$_etagPrefix$key';
    final tag = entry.etag == null ? null : '${entry.etag} ${entry.uri}';
    // For a get with no TTL, a body and tag the prefs already hold, as this
    // process wrote them less than [_rewriteUnchangedAfter] ago, are left
    // alone: only the stamp would change. Memory above took the new stamp
    // all the same.
    final writtenAt = _writtenAt[key];
    if (flight.keepStamp &&
        writtenAt != null &&
        !entry.at.isBefore(writtenAt) &&
        entry.at.difference(writtenAt) < _rewriteUnchangedAfter &&
        prefs.getString(tagKey) == tag &&
        _isLine(
            prefs.getString('$_prefsPrefix$key'), writtenAt, entry.body)) {
      return;
    }
    // Every write re-checks first: an invalidate or a sign-out landing
    // between two of them got the old body or tag written back. Check and
    // write are one step, as the prefs cache updates synchronously.
    //
    // A tag that no longer matches goes before the body is replaced and the
    // new one only after it: a process killed between the writes leaves a
    // body with no tag, fetched in full next time, never a body under another
    // body's tag for a 304 to vouch for.
    if (flight.detached) return;
    if (prefs.getString(tagKey) != tag) {
      await prefs.remove(tagKey);
      if (flight.detached) return;
    }
    await prefs.setString('$_prefsPrefix$key',
        '${entry.at.millisecondsSinceEpoch}|${entry.body}');
    if (flight.detached) return;
    // Only the stamp: the skip above reads the body and tag back from prefs.
    _writtenAt[key] = entry.at;
    if (tag == null || prefs.getString(tagKey) == tag) return;
    await prefs.setString(tagKey, tag);
  }

  /// Whether [raw] is exactly `"<at as epochMs>|<body>"`, checked without
  /// building a body-sized string on every poll.
  static bool _isLine(String? raw, DateTime at, String body) {
    final stamp = '${at.millisecondsSinceEpoch}|';
    return raw != null &&
        raw.length == stamp.length + body.length &&
        raw.startsWith(stamp) &&
        raw.endsWith(body);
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
    _writtenAt.removeWhere((k, _) => k.contains(fragment));
    // A request already running was sent before the mutation: the next get
    // must not join it, nor its answer land over the drop.
    _detachWhere((k) => k.contains(fragment));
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

  /// The URL [body] (and [etag]) came from.
  final Uri? uri;
  _Entry(this.at, this.body, [this.etag, this.uri]);
}

/// What a fetch came back with; [changed] is false for a 304.
typedef _Answer = ({String body, bool changed});

/// One request in flight; [detached] once [ApiCache._detachWhere] cut it
/// loose.
class _Flight {
  _Flight(this.keepStamp);
  final Completer<_Answer?> done = Completer();
  bool detached = false;

  /// Started by a get with no TTL, so an unchanged answer may leave the
  /// disk stamp as it is (see [ApiCache._rewriteUnchangedAfter]).
  final bool keepStamp;
}
