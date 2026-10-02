import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'app_sync.dart';
import 'secure_http.dart' as http; // pinned client: Bearer token + telemetry

/// The Profile numbers last seen for one account, read back from disk.
class ProfileSnapshot {
  const ProfileSnapshot({this.progress, this.savedCount, required this.at});

  /// The six display fields of `/progress`, or null if never written.
  final Map<String, dynamic>? progress;

  /// Null when the count was never measured. Never 0 for "unknown": "0 saved
  /// spots" is a claim about the traveller, and a wrong one.
  final int? savedCount;

  /// When this was last written.
  final DateTime at;
}

/// What one [ProfileCache.refresh] brought back. Each field is null when its
/// request failed (non-200, timeout, throw) — the other two still count.
class ProfileRefresh {
  const ProfileRefresh({this.avatarPath, this.progress, this.savedCount});

  /// Canonical ([ApiConfig.mediaPath]) form, or null if absent or blank.
  final String? avatarPath;

  /// The FULL `/progress` payload, `completed_place_ids` and `vault`
  /// included, for `ProgressSync.instance.apply` — which `ProgressSync.refresh`
  /// has already run on it; a second apply sets the same numbers. Only six
  /// fields of it ever reach disk. Also null for a reply that landed after
  /// its account signed out.
  final Map<String, dynamic>? progress;

  final int? savedCount;
}

/// Profile's level, XP bar and saved-spots count, kept on disk so the tab can
/// paint them the moment it opens.
///
/// It cached nothing before. Every open made three SEQUENTIAL GETs — `/user`,
/// `/saved-places`, `/progress` — each on the default 30 s deadline, with the
/// email pasted into the path unencoded and every failure swallowed, and the
/// page sat on "Level 0" and "0 saved spots" until the last one answered.
///
/// This is a cache to paint from, not a reason to skip requests: `/user` must
/// still be called on every open, because the server reactivates a
/// soft-deleted account there (and syncs dob/gender). [refresh] therefore
/// always asks all three — just at once, on a 10 s deadline each.
///
/// One prefs key, scoped to the email that wrote it. There is no clear():
/// sign-out already wipes every pref (`prefs.clear()` in main.dart's
/// `_logOut`), and a read for any other account returns null regardless.
/// That holds only if nothing writes after the wipe, and a refresh still in
/// flight at sign-out answers afterwards — so a write is stored only for the
/// account in prefs `user_email` now, and is dropped for anyone else.
class ProfileCache {
  ProfileCache._();
  static final ProfileCache instance = ProfileCache._();

  static const _prefsKey = 'profile_cache_v1';

  /// A third of the app-wide default. Profile paints from disk first, so a
  /// slow network costs freshness, not a blank screen — no reason to hold a
  /// socket for 30 s on a tab the traveller may already have left.
  static const _timeout = Duration(seconds: 10);

  /// The only `/progress` fields written to disk. Deliberately not
  /// `completed_place_ids` (ProgressSync and the offline queue own that) and
  /// never `vault`: it is a coin secret CoinVault hashes before storing, and a
  /// plain copy in prefs would undo exactly that.
  static const _displayFields = [
    'total_xp',
    'level',
    'xp_into_level',
    'xp_for_next_level',
    'level_progress',
    'completed_count',
  ];

  /// Swappable for tests. In production it is the one pinned client every
  /// other call goes through, so the Bearer token and API telemetry still
  /// apply. `late` so it is built on first use, not with [instance]: tests
  /// swap it before it is ever read.
  @visibleForTesting
  late http.Client client = http.pinnedClient;

  /// One refresh per account at a time. Profile can open, rebuild and be
  /// re-entered within a second; each would otherwise send its own three.
  final Map<String, Future<ProfileRefresh>> _inFlight = {};

  static String _norm(String email) => email.trim().toLowerCase();

  /// The last numbers written for [email], or null if none — including when
  /// the stored ones belong to a different account.
  Future<ProfileSnapshot?> read(String email) async {
    final stored = _stored(await SharedPreferences.getInstance(), email);
    if (stored == null) return null;
    final progress = stored['progress'];
    final saved = stored['saved_count'];
    final at = stored['at'];
    return ProfileSnapshot(
      progress: progress is Map ? Map<String, dynamic>.from(progress) : null,
      savedCount: saved is int ? saved : null,
      at: DateTime.fromMillisecondsSinceEpoch(at is int ? at : 0),
    );
  }

  /// Stores the display fields of a `/progress` (or `/visit`) payload.
  /// Merged over what is there, as `ProgressSync.apply` does, so a payload
  /// carrying only some fields does not blank the rest.
  Future<void> writeProgress(String email, Map<String, dynamic> payload) =>
      _write(email, progress: payload);

  /// Stores the saved-spots count, keeping the progress beside it.
  Future<void> writeSavedCount(String email, int count) =>
      _write(email, savedCount: count);

  /// Asks the server for all three again, concurrently. A second call for
  /// the same account while one is in flight gets that same Future.
  Future<ProfileRefresh> refresh(String email) {
    final key = _norm(email);
    if (key.isEmpty) return Future.value(const ProfileRefresh());
    // A block body, not `=> _inFlight.remove(key)`: remove() returns the
    // stored Future, which IS this whenComplete's own result, and
    // whenComplete waits on a Future its callback returns — so it would wait
    // on itself, forever.
    return _inFlight[key] ??= _refresh(email).whenComplete(() {
      _inFlight.remove(key);
    });
  }

  /// Just the saved-spots count, for when a save/unsave changes it. Returns
  /// null on any failure, leaving the stored count as it was.
  Future<int?> refreshSavedCount(String email) async {
    if (_norm(email).isEmpty) return null;
    final saved =
        await _getJson(_url('users/${_encoded(email)}/saved-places'));
    if (saved is! List) return null;
    await _writeBestEffort(email, savedCount: saved.length);
    return saved.length;
  }

  Future<ProfileRefresh> _refresh(String email) async {
    final results = await Future.wait([
      _getJson(_url('user/${_encoded(email)}')),
      _getJson(_url('users/${_encoded(email)}/saved-places')),
      // Through ProgressSync, which Explore's open shares: each tab sent its
      // own /progress, often a second apart. Duration.zero because opening
      // or pulling Profile wants a fresh answer, but it still joins one
      // already in flight. Already applied there; null if it failed or the
      // account signed out meanwhile.
      ProgressSync.instance.refresh(email, maxAge: Duration.zero),
    ]);
    final user = results[0];
    final saved = results[1];
    final progress = results[2];

    final avatar = user is Map ? user['profile_image_url'] : null;
    final avatarPath = ApiConfig.mediaPath(avatar is String ? avatar : null);
    final savedCount = saved is List ? saved.length : null;
    final payload =
        progress is Map ? Map<String, dynamic>.from(progress) : null;

    // A part that failed writes nothing: the last known value stays on disk.
    if (payload != null || savedCount != null) {
      await _writeBestEffort(email, progress: payload, savedCount: savedCount);
    }
    return ProfileRefresh(
        avatarPath: avatarPath, progress: payload, savedCount: savedCount);
  }

  static Uri _url(String path) =>
      Uri.parse('${ApiConfig.baseUrl}/api/app/$path');

  /// An email is not a path segment: a '/', '?' or '#' in one would name a
  /// different resource, so it is encoded in every URL built here.
  static String _encoded(String email) => Uri.encodeComponent(email.trim());

  /// The decoded body of a 200, or null for anything else. Each request
  /// fails on its own, so one slow endpoint cannot cost the other two.
  Future<Object?> _getJson(Uri uri) async {
    try {
      final res = await client.get(uri).timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body);
    } catch (_) {
      return null;
    }
  }

  /// The stored entry if it belongs to [email], else null. Synchronous on
  /// purpose, see [_write].
  static Map<String, dynamic>? _stored(SharedPreferences prefs, String email) {
    final key = _norm(email);
    if (key.isEmpty) return null;
    final raw = prefs.getString(_prefsKey);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final owner = decoded['email'];
      return owner is String && _norm(owner) == key ? decoded : null;
    } catch (_) {
      return null; // a damaged entry is no entry; the next write replaces it
    }
  }

  /// The disk copy is a convenience; the network answer is the point. A
  /// write that throws must not fail the refresh it came from, or the caller
  /// loses the payload `ProgressSync.apply` needs (completed ids, vault) over
  /// a cache it could have done without.
  Future<void> _writeBestEffort(String email,
      {Map<String, dynamic>? progress, int? savedCount}) async {
    try {
      await _write(email, progress: progress, savedCount: savedCount);
    } catch (e) {
      if (kDebugMode) debugPrint('ProfileCache: write failed: $e');
    }
  }

  Future<void> _write(String email,
      {Map<String, dynamic>? progress, int? savedCount}) async {
    final key = _norm(email);
    if (key.isEmpty) return;
    // Read, merge and set with no await between them. setString updates the
    // in-memory copy synchronously, so a refresh landing while a live update
    // writes through cannot read the same old entry and drop the other's
    // field. Another account's entry is dropped, not merged into.
    final prefs = await SharedPreferences.getInstance();
    // Only for whoever is signed in now. A refresh that answers after
    // _logOut's prefs.clear() would otherwise put the signed-out account's
    // numbers back on a phone that was just wiped of them.
    if (_norm(prefs.getString('user_email') ?? '') != key) return;
    final current = _stored(prefs, email) ?? const <String, dynamic>{};
    final kept = current['progress'];
    final mergedProgress = <String, dynamic>{
      if (kept is Map) ...Map<String, dynamic>.from(kept),
      if (progress != null)
        for (final f in _displayFields)
          if (progress[f] != null) f: progress[f],
    };
    final count = savedCount ?? current['saved_count'];
    await prefs.setString(
        _prefsKey,
        jsonEncode({
          'email': email.trim(),
          if (mergedProgress.isNotEmpty) 'progress': mergedProgress,
          if (count is int) 'saved_count': count,
          'at': DateTime.now().millisecondsSinceEpoch,
        }));
  }
}
