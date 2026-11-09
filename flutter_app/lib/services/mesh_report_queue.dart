import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'secure_http.dart' as http; // pinned client (SSL pinning + sanitizers)
import 'telemetry_service.dart';

/// Posts one report; the shape of `http.post`, so tests can stand in for it.
typedef MeshReportPost = Future<http.Response> Function(Uri url,
    {Map<String, String>? headers, Object? body});

/// Store-and-forward reporting for Offline Nearby (the BLE mesh).
///
/// The whole point of the mesh is that it works with no internet, so a report
/// filed out there cannot be posted at the time it is made — and the server
/// never saw the message being reported, because it travelled phone-to-phone
/// and was end-to-end encrypted. The reporter's device is therefore the only
/// witness, which is why the report carries a snapshot of the offending text.
///
/// The flow mirrors [OfflineVisitQueue]: write a timestamped payload to disk
/// immediately, tell the user it is filed, and push it to moderation the
/// moment connectivity returns.
///
/// A report leaves the queue only when the server took it (2xx), or refused
/// it in a way retrying cannot fix (400, 413, 422 -- see [_permanent]).
/// Everything else keeps it and backs off. Every non-200 used to delete it,
/// so a deploy's 502 or a 429 threw away a report moderation never saw.
class MeshReportQueue {
  MeshReportQueue._()
      : _post = _defaultPost,
        _now = DateTime.now,
        _onDropped = TelemetryService.instance.recordAnomaly;
  static final MeshReportQueue instance = MeshReportQueue._();

  /// A queue with its network, clock and drop record stubbed. It shares the
  /// on-disk queue, so construct one per test after mocking preferences.
  @visibleForTesting
  MeshReportQueue.forTest({
    required MeshReportPost post,
    required DateTime Function() now,
    required void Function(String name, String detail) onDropped,
  })  : _post = post,
        _now = now,
        _onDropped = onDropped;

  static Future<http.Response> _defaultPost(Uri url,
          {Map<String, String>? headers, Object? body}) =>
      http.post(url, headers: headers, body: body);

  final MeshReportPost _post;
  final DateTime Function() _now;
  final void Function(String name, String detail) _onDropped;

  static const _prefsKey = 'mesh_report_queue';

  /// Retry bookkeeping, stored inside each queued report and never posted.
  static const _retryKey = '_retry';

  /// Refusals the route returns for a report that can never be accepted:
  /// no node id left after sanitising (or the sanitiser refused the body),
  /// a body over the JSON cap, and a schema failure. A duplicate is not one
  /// of them -- the route answers a repeat with 200.
  static const _permanent = {400, 413, 422};

  /// Backoff after the server refused a report it may yet accept.
  static const _firstDelay = Duration(seconds: 30);
  static const _longestDelay = Duration(hours: 6);

  /// The most a `Retry-After` is trusted for, so a bad header cannot park a
  /// report for a year.
  static const _longestRetryAfter = Duration(hours: 24);

  /// Backoff while the network itself is failing. Short, and lifted the
  /// moment connectivity comes back, because the common case is a blip.
  static const _firstNetworkDelay = Duration(seconds: 60);
  static const _longestNetworkDelay = Duration(minutes: 15);

  /// The cap. A report is given up on only after a reachable server has
  /// refused it at least this many times AND for at least this long. Either
  /// alone would be wrong: twenty refusals come in three days of an outage,
  /// and thirty days could be one refusal and a month in the hills. Time
  /// offline never counts, and neither does a 401 (see [_countsTowardsCap]).
  static const _capRefusals = 20;
  static const _capAge = Duration(days: 30);

  /// Reasons offered in the UI — same vocabulary as a Connect report so the
  /// admin sees one consistent set.
  static const reasons = <String>[
    'Harassment or abuse',
    'Inappropriate content',
    'Scam or spam',
    'Threats or violence',
    'Other',
  ];

  final List<Map<String, dynamic>> _queue = [];
  bool _loaded = false;
  Future<void>? _sync;
  bool _again = false;
  Timer? _fallbackTimer;
  StreamSubscription? _connectivitySub;

  /// No report is sent before this. Set by a network failure (the phone is
  /// offline) or by a 429/5xx (the server is struggling, not one report).
  DateTime? _holdUntil;
  bool _holdIsNetwork = false;
  int _networkFailures = 0;
  int _serverFailures = 0;

  /// Reports filed but not yet delivered — surfaced in the UI so the user
  /// knows the report is real and still pending, not silently dropped.
  final ValueNotifier<int> pending = ValueNotifier(0);

  /// Start the background worker. Call once at app startup.
  Future<void> init() async {
    await _load();
    _connectivitySub ??=
        Connectivity().onConnectivityChanged.listen((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      if (online && _queue.isNotEmpty) onlineAgain();
    });
    _fallbackTimer ??= Timer.periodic(const Duration(seconds: 60), (_) {
      if (_queue.isNotEmpty) syncNow();
    });
    if (_queue.isNotEmpty) syncNow();
  }

  Future<void> _load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null) {
        _queue
          ..clear()
          ..addAll((jsonDecode(raw) as List).cast<Map<String, dynamic>>());
      }
    } catch (_) {}
    _loaded = true;
    pending.value = _queue.length;
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(_queue));
    } catch (_) {}
    pending.value = _queue.length;
  }

  /// File a report against a mesh node. Returns as soon as it is on disk —
  /// delivery happens later, whenever the network comes back.
  ///
  /// [context] is the surface it happened on ('chat' | 'broadcast' | 'people')
  /// and [messageText] is the offending message, if there was a specific one.
  Future<void> fileReport({
    required String reporterEmail,
    required String nodeId,
    required String peerName,
    required String reason,
    required String context,
    String? messageText,
  }) async {
    await _load();
    _queue.add({
      'reporter_email': reporterEmail,
      'node_id': nodeId,
      'peer_name': peerName,
      'reason': reason,
      'context': context,
      // Evidence: the server never saw this message, so the report carries it.
      'message_text': (messageText ?? '').trim(),
      'captured_at': DateTime.now().toUtc().toIso8601String(),
    });
    await _persist();
    unawaited(syncNow());
  }

  /// The network is back: lift a hold the network failure put on the queue
  /// and send. A hold the server asked for (429/5xx) stays.
  Future<void> onlineAgain() {
    if (_holdIsNetwork) {
      _holdUntil = null;
      _networkFailures = 0;
    }
    return syncNow();
  }

  /// Push every report that is due. A call made while a sync is running
  /// waits for it, and that sync goes round once more so a report filed
  /// meanwhile is not left for the next timer tick.
  Future<void> syncNow() {
    if (_sync != null) {
      _again = true;
      return _sync!;
    }
    return _sync = _run().whenComplete(() => _sync = null);
  }

  Future<void> _run() async {
    await _load();
    do {
      _again = false;
      await _pass();
    } while (_again);
  }

  Future<void> _pass() async {
    for (final item in List.of(_queue)) {
      final now = _now();
      if (_waiting(_holdUntil, now)) return;
      final retry = _retryOf(item);
      if (_waiting(DateTime.tryParse('${retry['next_at'] ?? ''}'), now)) {
        continue;
      }

      final http.Response res;
      try {
        res = await _post(
          Uri.parse('${ApiConfig.baseUrl}/api/app/mesh-reports'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(Map.of(item)..remove(_retryKey)),
        );
      } catch (_) {
        // Offline, a dropped connection or the deadline: says nothing about
        // the report, so it keeps its place and its counters.
        _networkFailures++;
        _hold(_backoff(_firstNetworkDelay, _longestNetworkDelay,
            _networkFailures), network: true);
        return;
      }
      _networkFailures = 0;
      final status = res.statusCode;

      if (status >= 200 && status < 300) {
        _serverFailures = 0;
        _queue.remove(item);
        await _persist();
        debugPrint('MeshReportQueue: delivered report on ${item['node_id']}');
        continue;
      }
      if (_permanent.contains(status)) {
        _queue.remove(item);
        await _persist();
        _onDropped('mesh_report_rejected', 'status $status');
        debugPrint('MeshReportQueue: report rejected ($status)');
        continue;
      }

      // Kept. The server answered, so this is a refusal of this report.
      final refusals = (retry['refusals'] as int? ?? 0) + 1;
      final counts = _countsTowardsCap(status);
      final counted = (retry['counted'] as int? ?? 0) + (counts ? 1 : 0);
      final firstAt = DateTime.tryParse('${retry['first_at'] ?? ''}') ??
          (counts ? now : null);
      if (counts &&
          counted >= _capRefusals &&
          now.difference(firstAt!) >= _capAge) {
        _queue.remove(item);
        await _persist();
        _onDropped('mesh_report_expired',
            'status $status after $counted refusals');
        debugPrint('MeshReportQueue: gave up on a report ($status)');
        continue;
      }
      final serverWide = status == 429 || status >= 500;
      if (serverWide) _serverFailures++;
      // Retry-After is a floor: never sooner than the server asked, and
      // never sooner than our own backoff, so a "0" cannot spin the queue.
      final asked = _retryAfter(res, now) ?? Duration.zero;
      Duration atLeast(Duration d) => d > asked ? d : asked;
      item[_retryKey] = {
        'refusals': refusals,
        'counted': counted,
        if (firstAt != null) 'first_at': firstAt.toUtc().toIso8601String(),
        'next_at': now
            .add(atLeast(_backoff(_firstDelay, _longestDelay, refusals)))
            .toUtc()
            .toIso8601String(),
      };
      // To the back, so one report that always fails cannot starve the rest.
      _queue
        ..remove(item)
        ..add(item);
      await _persist();
      debugPrint('MeshReportQueue: report kept after $status');
      if (serverWide) {
        _hold(atLeast(_backoff(_firstDelay, _longestDelay, _serverFailures)),
            network: false);
        return;
      }
      // A 401 or an unexpected 4xx is about this report (another account's,
      // say), so the others still get their turn.
    }
  }

  /// Whether a refusal moves a report towards being given up on. A 401 means
  /// this phone is not signed in as the reporter -- signed out, an expired
  /// session, or another account now. Signing back in delivers it, so it
  /// is never dropped for that. (The queue is shared by every account on the
  /// phone; scoping it per account is a separate change.)
  static bool _countsTowardsCap(int status) => status != 401;

  /// Whether [until] is still ahead. A wait longer than any this queue ever
  /// sets means the clock moved (a phone that booted in 2030 and was then
  /// corrected), and honouring it would strand the report, so it is over.
  static bool _waiting(DateTime? until, DateTime now) =>
      until != null &&
      now.isBefore(until) &&
      until.difference(now) <= _longestRetryAfter;

  Map<String, dynamic> _retryOf(Map<String, dynamic> item) {
    final r = item[_retryKey];
    return r is Map ? Map<String, dynamic>.from(r) : const {};
  }

  void _hold(Duration wait, {required bool network}) {
    _holdUntil = _now().add(wait);
    _holdIsNetwork = network;
  }

  static Duration _backoff(Duration first, Duration longest, int failures) {
    final shift = (failures - 1).clamp(0, 20);
    final ms = first.inMilliseconds * (1 << shift);
    return ms >= longest.inMilliseconds
        ? longest
        : Duration(milliseconds: ms);
  }

  /// `Retry-After` as seconds or an HTTP date, clamped to a day. Null when
  /// absent or unreadable, so the computed backoff applies.
  static Duration? _retryAfter(http.Response res, DateTime now) {
    final raw = res.headers['retry-after']?.trim();
    if (raw == null || raw.isEmpty) return null;
    Duration? wait;
    final seconds = int.tryParse(raw);
    if (seconds != null) {
      wait = Duration(seconds: seconds);
    } else {
      try {
        wait = HttpDate.parse(raw).difference(now);
      } catch (_) {
        return null;
      }
    }
    if (wait.isNegative) return Duration.zero;
    return wait > _longestRetryAfter ? _longestRetryAfter : wait;
  }
}
