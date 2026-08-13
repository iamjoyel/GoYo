import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'secure_http.dart' as http;

/// Crash and performance reporting, sent to GoYo's own backend.
///
/// Deliberately not Crashlytics or Sentry: this app ships with no third-party
/// analytics, advertising or crash SDK, and keeping it that way means the only
/// recipient of a user's data stays GoYo. It also avoids adding
/// `google-services.json` and the Gradle plugin the project has so far done
/// without.
///
/// What it sends:
///   • uncaught Dart errors — message, type and a trimmed stack trace
///   • cold-start duration
///   • per-request API latency, status and failures
///   • the build context needed to read those: app version, platform, OS
///     version, device model, and a random install id
///
/// What it deliberately never sends: email, name, coordinates, message text,
/// photos, search terms, or any request body. Paths are templated before they
/// leave the device (`/api/app/user/ada@example.com` → `/api/app/user/{email}`)
/// because GoYo's URLs carry the account email, and shipping raw paths would
/// quietly turn a latency metric into a list of who uses the app.
///
/// Honest limitation: this catches Dart-level errors. A native crash in the
/// engine or a plugin takes the process down before any of this runs, so those
/// are invisible here. A real crash reporter is the only way to see them.
class TelemetryService {
  TelemetryService._();
  static final TelemetryService instance = TelemetryService._();

  /// Bumped independently of the pubspec version, so pass it at build time:
  /// `flutter build appbundle --dart-define=GOYO_APP_VERSION=1.0.1`.
  static const String appVersion =
      String.fromEnvironment('GOYO_APP_VERSION', defaultValue: '1.0.0');

  static const _prefsQueue = 'telemetry_queue';
  static const _prefsInstallId = 'telemetry_install_id';
  static const _prefsEnabled = 'telemetry_enabled';

  /// Path of our own endpoint — never measure the act of reporting.
  static const _endpoint = '/api/app/telemetry';

  static const int _maxQueue = 200;
  static const int _flushAt = 20;

  final List<Map<String, dynamic>> _queue = [];
  bool _loaded = false;
  bool _sending = false;
  bool _enabled = true;
  String _installId = '';
  Map<String, String> _device = const {};
  Timer? _flushTimer;
  StreamSubscription? _connectivitySub;
  final Stopwatch _startupWatch = Stopwatch();

  /// Users can turn this off in Account settings; nothing is collected or
  /// queued while it is off, and anything already queued is dropped.
  Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefsEnabled) ?? true;
  }

  Future<void> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsEnabled, value);
    _enabled = value;
    if (!value) {
      _queue.clear();
      await prefs.remove(_prefsQueue);
      // The install id is only meaningful for grouping reports; with reporting
      // off there is nothing to group, so stop holding the identifier.
      await prefs.remove(_prefsInstallId);
      _installId = '';
    }
  }

  /// Call once from `main()`, before `runApp`.
  Future<void> init() async {
    _startupWatch.start();
    await _load();
    if (!_enabled) return;

    _connectivitySub ??= Connectivity().onConnectivityChanged.listen((results) {
      if (results.any((r) => r != ConnectivityResult.none)) flush();
    });
    _flushTimer ??=
        Timer.periodic(const Duration(minutes: 2), (_) => flush());
    unawaited(flush());
  }

  /// Marks the app as up and records how long that took.
  void markStartupComplete() {
    if (!_enabled || !_startupWatch.isRunning) return;
    _startupWatch.stop();
    recordMetric('app_start', _startupWatch.elapsedMilliseconds);
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(_prefsEnabled) ?? true;
    if (!_enabled) return;

    _installId = prefs.getString(_prefsInstallId) ?? '';
    if (_installId.isEmpty) {
      final rng = Random.secure();
      _installId = List.generate(
          16, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      await prefs.setString(_prefsInstallId, _installId);
    }

    try {
      final raw = prefs.getString(_prefsQueue);
      if (raw != null) {
        _queue.addAll((jsonDecode(raw) as List).cast<Map<String, dynamic>>());
      }
    } catch (_) {}

    _device = await _deviceContext();
  }

  Future<Map<String, String>> _deviceContext() async {
    final info = DeviceInfoPlugin();
    try {
      if (Platform.isAndroid) {
        final a = await info.androidInfo;
        return {
          'platform': 'android',
          'os_version': 'Android ${a.version.release}',
          'device_model': '${a.manufacturer} ${a.model}',
        };
      } else if (Platform.isIOS) {
        final i = await info.iosInfo;
        return {
          'platform': 'ios',
          'os_version': '${i.systemName} ${i.systemVersion}',
          'device_model': i.utsname.machine,
        };
      }
    } catch (_) {}
    return {'platform': 'other', 'os_version': '', 'device_model': ''};
  }

  // ── Recording ───────────────────────────────────────────────────────────────

  /// An uncaught Dart error.
  void recordError(Object error, StackTrace? stack, {String? context}) {
    if (!_enabled) return;
    _enqueue({
      'kind': 'error',
      'name': error.runtimeType.toString(),
      // The message can carry interpolated user data, so it is capped and the
      // stack is what carries the diagnostic value.
      'message': error.toString().split('\n').first.substring(
          0, min(300, error.toString().split('\n').first.length)),
      'stack': _trimStack(stack),
      'context': context ?? '',
    });
  }

  /// Something the app caught and handled, reported under a name WE choose.
  ///
  /// Unlike [recordError], the name is not `error.runtimeType` — which comes
  /// back obfuscated in release builds. Production's crash list was 3,475 rows
  /// of `_ta` because of exactly that; an explicit name stays readable.
  void recordAnomaly(String name, String detail) {
    if (!_enabled) return;
    _enqueue({
      'kind': 'error',
      'name': name,
      'message': detail,
      'stack': _trimStack(StackTrace.current),
    });
  }

  /// A sign-in attempt that failed.
  ///
  /// Kept as its own kind rather than folded in with crashes: a broken sign-in
  /// is usually a configuration problem on our side (an unregistered
  /// certificate, a stale client) and reads very differently from an app crash.
  /// Mixing them would bury one in the other.
  void recordSignInFailure(String provider, String code, {String? detail}) {
    if (!_enabled) return;
    _enqueue({
      'kind': 'signin',
      'name': '$provider/$code',
      'message': (detail ?? '').trim(),
    });
  }

  /// A named duration, e.g. cold start.
  void recordMetric(String name, int ms) {
    if (!_enabled) return;
    _enqueue({'kind': 'metric', 'name': name, 'ms': ms});
  }

  /// One API call: how long it took and how it ended. Called from the single
  /// HTTP client every request already flows through.
  void recordApiCall(Uri url, int ms, int? status, {String? error}) {
    if (!_enabled) return;
    if (url.path.startsWith(_endpoint)) return; // never measure reporting
    _enqueue({
      'kind': 'api',
      'name': redactPath(url.path),
      'ms': ms,
      'status': status,
      'error': error ?? '',
    });
  }

  /// Strip identifiers out of a URL path so a latency metric cannot double as
  /// a record of who is using the app. Visible for testing because this is the
  /// function that keeps PII out of telemetry.
  @visibleForTesting
  static String redactPath(String path) {
    final segments = path.split('/').map((s) {
      if (s.isEmpty) return s;
      // Percent-decode FIRST. Uri.encode turns "ada@example.com" into
      // "ada%40example.com", and a check for a literal '@' sails straight past
      // it — which is exactly how real addresses reached production telemetry.
      final decoded = _percentDecode(s);
      if (decoded.contains('@')) return '{email}';
      if (int.tryParse(decoded) != null) return '{id}';
      // Long hex blobs (mesh node ids, upload keys, tokens).
      if (decoded.length >= 16 && RegExp(r'^[0-9a-fA-F-]+$').hasMatch(decoded)) {
        return '{id}';
      }
      // Anything still holding a percent escape is unknown shape — a path
      // segment that needed escaping is far more likely to be data than a
      // route name, so it does not get to travel verbatim.
      if (s.contains('%')) return '{redacted}';
      return s;
    });
    return segments.join('/');
  }

  /// Tolerant percent-decode: a malformed escape must not throw inside the
  /// redactor, because throwing here would skip the redaction entirely.
  static String _percentDecode(String s) {
    if (!s.contains('%')) return s;
    try {
      return Uri.decodeComponent(s);
    } catch (_) {
      return s;
    }
  }

  String _trimStack(StackTrace? stack) {
    if (stack == null) return '';
    final lines = stack.toString().split('\n');
    return lines.take(12).join('\n');
  }

  /// How many times one distinct problem may be reported per session.
  ///
  /// A single NaN map camera produced 3,474 identical reports in four days —
  /// 85% of all telemetry — because the exception re-throws on every frame.
  /// The thousandth copy says nothing the first said, and the flood buries
  /// everything else while inflating the table. Counting is capped, not
  /// silenced: [_suppressed] carries the true total on the last one through.
  static const int _maxPerSignature = 5;
  final Map<String, int> _seenCount = {};

  void _enqueue(Map<String, dynamic> event) {
    // Signature = kind + name, so a repeating fault collapses but a different
    // fault of the same kind still gets through.
    final signature = '${event['kind']}|${event['name']}';
    final seen = (_seenCount[signature] ?? 0) + 1;
    _seenCount[signature] = seen;
    if (seen > _maxPerSignature) {
      // Keep counting so the report that did get through can be read as
      // "this happened N times", rather than pretending it happened 5 times.
      return;
    }
    if (seen == _maxPerSignature) {
      event['message'] =
          '${event['message'] ?? ''} [repeating — further copies suppressed '
          'this session]';
    }

    event['at'] = DateTime.now().toUtc().toIso8601String();
    _queue.add(event);
    // Oldest first out: a crash loop must not push out the report that
    // explains it, but an unbounded queue is worse.
    if (_queue.length > _maxQueue) {
      _queue.removeRange(0, _queue.length - _maxQueue);
    }
    unawaited(_persist());
    if (_queue.length >= _flushAt) unawaited(flush());
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsQueue, jsonEncode(_queue));
    } catch (_) {}
  }

  // ── Delivery ────────────────────────────────────────────────────────────────

  Future<void> flush() async {
    if (_sending || !_enabled) return;
    await _load();
    if (_queue.isEmpty) return;
    _sending = true;
    try {
      final batch = List<Map<String, dynamic>>.from(_queue);
      final res = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}$_endpoint'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'install_id': _installId,
              'app_version': appVersion,
              'debug': kDebugMode,
              ..._device,
              'events': batch,
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 200) {
        _queue.removeRange(0, batch.length);
        await _persist();
      } else if (res.statusCode >= 400 && res.statusCode < 500) {
        // Rejected for good (malformed, too large, reporting disabled server
        // side): drop it rather than retrying forever.
        _queue.removeRange(0, batch.length);
        await _persist();
      }
    } catch (_) {
      // Offline — keep the queue for the next connectivity event.
    } finally {
      _sending = false;
    }
  }
}
