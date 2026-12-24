import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api_config.dart';
import 'auth_service.dart';
import 'secure_http.dart' as http;
import 'session_token_store.dart';

/// Live events pushed by the Connect backend over `/ws/connect/{email}`:
/// `match`, `intro` and `message`; `message_changed` for one that was edited,
/// deleted or liked; `group_message`, `group_message_changed`, `group_changed`
/// and `group_invite`; and [ready].
///
/// This is the foreground channel: while the app is open, match and message
/// alerts arrive instantly here. While it is closed the same events reach the
/// phone as FCM pushes instead (see `PushService`), and anything missed either
/// way is still recoverable from `/api/connect/notifications`.
class ConnectService {
  ConnectService._();

  static final ConnectService instance = ConnectService._();

  WebSocketChannel? _channel;
  String? _email;
  Timer? _reconnectTimer;

  final _events = StreamController<Map<String, dynamic>>.broadcast();

  /// The `type` of the event that says this phone hears everything from now on,
  /// each time the connection comes up. What was sent while it was down never
  /// arrives, so a page that is open reads again.
  static const String ready = 'ready';

  /// Events come in bursts. A page that reads again because of one waits this
  /// long, so that it reads once for all of them.
  static const Duration burst = Duration(milliseconds: 350);

  /// All live events (match + message) for pages that want them.
  Stream<Map<String, dynamic>> get events => _events.stream;

  /// Unread messages across all chats and groups — drives the Chats tab badge.
  final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);

  /// Like a traveller. Returns the server's result, or null if the call did
  /// not get through.
  ///
  /// Lives here rather than in a page because two screens now do it — the
  /// swipe deck and the search results — and a "like" that behaves differently
  /// depending on where it was tapped would be a bug waiting to happen.
  /// `{'matched': true, 'other': {...}}` means it was mutual.
  /// [source] is 'deck', 'nearby' or 'search' — each has its own daily budget,
  /// and [dwellMs] is how long the profile was on screen before the decision.
  ///
  /// Returns `{limited: true, detail: ...}` when the daily budget is spent, so
  /// the caller can say so rather than showing a generic failure.
  static Future<Map<String, dynamic>?> like(
    String swiperEmail,
    String targetId, {
    String source = 'deck',
    int? dwellMs,
  }) async {
    try {
      final res = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/swipe'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode({
          'swiper_email': swiperEmail,
          'target_id': targetId,
          'action': 'like',
          'source': source,
          'dwell_ms': ?dwellMs,
        }),
      ).timeout(const Duration(seconds: 20));
      if (res.statusCode == 200) {
        return Map<String, dynamic>.from(jsonDecode(res.body));
      }
      if (res.statusCode == 429) {
        String detail = 'You have reached today\'s limit.';
        try {
          detail = (jsonDecode(res.body)['detail'] ?? detail).toString();
        } catch (_) {}
        return {'limited': true, 'detail': detail};
      }
    } catch (_) {}
    return null;
  }

  /// Opens (or re-targets) the live connection for [email].
  void connect(String email) {
    if (_email == email && _channel != null) return;
    disconnect();
    _email = email;
    _open();
  }

  Future<void> _open() async {
    final email = _email;
    if (email == null) return;
    final base = ApiConfig.baseUrl
        .replaceFirst('https://', 'wss://')
        .replaceFirst('http://', 'ws://');
    try {
      final channel =
          WebSocketChannel.connect(Uri.parse('$base/ws/connect/$email'));
      _channel = channel;
      // MUST await ready: connect() returns before the socket is open, and a
      // frame added first is dropped — the server then times out the auth
      // handshake and closes, which showed up as a 5-second reconnect loop.
      await channel.ready;
      _reconnectAttempts = 0;   // a real connection resets the backoff
      // The server accepts the handshake but delivers nothing until this
      // frame proves the session — otherwise anyone could subscribe to this
      // channel and read the messages as they arrive. Sent as a frame rather
      // than a ?token= so it never lands in server access logs.
      final String auth;
      try {
        auth = await authFrame();
      } on SessionTokenUnavailable {
        // The keystore cannot be read just now: no session to prove, so
        // this socket goes and the backoff tries again.
        unawaited(channel.sink.close());
        rethrow;
      }
      channel.sink.add(auth);
      channel.stream.listen(
        receive,
        onDone: _scheduleReconnect,
        onError: (_) => _scheduleReconnect(),
      );
    } catch (e) {
      debugPrint('Connect WS error: $e');
      _scheduleReconnect();
    }
  }

  /// One frame from the server.
  @visibleForTesting
  void receive(dynamic raw) {
    try {
      final data = Map<String, dynamic>.from(jsonDecode(raw));
      if (isUnread(data)) unreadCount.value = unreadCount.value + 1;
      _events.add(data);
    } catch (_) {}
  }

  /// Whether an event is a message for them to read, in a chat or group they did
  /// not mute. A group tells everybody in it of everything, so theirs from
  /// another phone comes back here too, and so do those that are not to be made
  /// anything of: by somebody they blocked, or a line the server added.
  static bool isUnread(Map<String, dynamic> event) {
    if (event['quiet'] == true) return false;
    if (event['type'] == 'message') return true;
    if (event['type'] != 'group_message') return false;
    final message = event['message'];
    return message is Map &&
        message['kind'] != 'system' &&
        message['mine'] != true &&
        message['hidden'] != true;
  }

  /// The frame that proves the session on a fresh socket. Throws
  /// [SessionTokenUnavailable] when the keystore cannot be read just now.
  @visibleForTesting
  static Future<String> authFrame() async {
    final token = await SessionTokenStore.instance.read();
    return jsonEncode({'type': 'auth', 'token': token});
  }

  /// How many times in a row the socket has failed to come up.
  int _reconnectAttempts = 0;

  /// Exponential backoff, capped.
  ///
  /// This was a flat five seconds with no backoff and no ceiling, so an hour
  /// with no signal meant roughly 720 connection attempts -- each one a wakeup,
  /// a DNS lookup and a TLS handshake that could not succeed. The first retry
  /// is still quick, because the common case is a blip.
  void _scheduleReconnect() {
    _channel = null;
    if (_email == null) return;
    _reconnectTimer?.cancel();
    final seconds = (5 * (1 << _reconnectAttempts.clamp(0, 5))).clamp(5, 300);
    _reconnectAttempts++;
    _reconnectTimer = Timer(Duration(seconds: seconds), _open);
  }

  void disconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _channel?.sink.close();
    _channel = null;
    _email = null;
    unreadCount.value = 0;
  }
}
