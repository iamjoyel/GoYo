import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'secure_http.dart' as http; // pinned client (SSL pinning + sanitizers)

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
class MeshReportQueue {
  MeshReportQueue._();
  static final MeshReportQueue instance = MeshReportQueue._();

  static const _prefsKey = 'mesh_report_queue';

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
  bool _syncing = false;
  Timer? _fallbackTimer;
  StreamSubscription? _connectivitySub;

  /// Reports filed but not yet delivered — surfaced in the UI so the user
  /// knows the report is real and still pending, not silently dropped.
  final ValueNotifier<int> pending = ValueNotifier(0);

  /// Start the background worker. Call once at app startup.
  Future<void> init() async {
    await _load();
    _connectivitySub ??=
        Connectivity().onConnectivityChanged.listen((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      if (online && _queue.isNotEmpty) syncNow();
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

  /// Push every queued report. Stops at the first network failure (still
  /// offline); permanent rejections are dropped so the queue can't wedge.
  Future<void> syncNow() async {
    if (_syncing) return;
    _syncing = true;
    try {
      await _load();
      while (_queue.isNotEmpty) {
        final item = _queue.first;
        try {
          final res = await http.post(
            Uri.parse('${ApiConfig.baseUrl}/api/app/mesh-reports'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(item),
          );
          if (res.statusCode == 200) {
            _queue.removeAt(0);
            await _persist();
            debugPrint('MeshReportQueue: delivered report on ${item['node_id']}');
          } else {
            // Permanent rejection (malformed, duplicate, not signed in as the
            // reporter): drop it rather than retrying forever.
            _queue.removeAt(0);
            await _persist();
            debugPrint(
                'MeshReportQueue: report rejected (${res.statusCode})');
          }
        } catch (_) {
          break; // still offline — retry on the next connectivity event
        }
      }
    } finally {
      _syncing = false;
    }
  }
}
