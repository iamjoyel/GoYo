import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'app_routing.dart';
import 'auth_service.dart';
import 'push_registration_memo.dart';
import 'secure_http.dart' as http;

/// Phone notifications through Firebase Cloud Messaging, for the times the
/// app is closed.
///
/// While the app is open the bell and the Connect websocket already announce
/// everything, so a push that arrives in the foreground is left alone: showing
/// a banner as well would announce the same message twice. What this adds is
/// delivery when nothing of GoYo is running — the system draws those itself —
/// and a tap on one lands where a tap on the bell would.
///
/// Firebase is optional. Until `google-services.json` ships, and on iOS where
/// there is no `GoogleService-Info.plist`, `Firebase.initializeApp()` throws;
/// the app then runs exactly as it did before push existed, and every method
/// here quietly does nothing. The same is true on the web.
class PushService {
  PushService._();

  static final PushService instance = PushService._();

  /// Set the first time the notification permission is asked for.
  /// `main.dart`'s sign-out wipes SharedPreferences and this with it, so the
  /// next sign-in may ask once more. That is harmless: Android itself stops
  /// showing the dialog to someone who has turned it down twice.
  static const _askedKey = 'push_permission_asked';

  Future<void>? _init;
  bool _ready = false;

  /// Whether Firebase came up, i.e. whether push can work on this install.
  bool get isReady => _ready;

  /// The sign-in still in flight, so a second call to [onSignedIn] joins it
  /// rather than asking and registering twice at once. Cleared when it
  /// finishes: a later sign-in in the same process -- another account after a
  /// deletion, or a retry after `getToken` failed offline -- must register
  /// again, not find a finished future and do nothing.
  Future<void>? _signedIn;

  /// Bumped by [signOut]. A sign-in still waiting on the permission dialog or
  /// on Google when the account signs out finds it changed and stops, instead
  /// of posting a token or re-subscribing for somebody who has gone.
  int _epoch = 0;

  StreamSubscription<String>? _tokenRefresh;

  /// The token deletion a sign-out started. A sign-in right behind it waits
  /// for it, or `getToken()` could hand back the token that is being killed.
  Future<void>? _deleting;

  /// The client [_register] and [_unregister] post through, swappable for
  /// tests as `AuthService.client` is. In production it is the one pinned
  /// client every other call goes through. `late` so it is built on first
  /// use, not with [instance]: tests swap it before it is ever read.
  @visibleForTesting
  late http.Client client = http.pinnedClient;

  /// Starts Firebase and routes a push the traveller tapped. Safe to call more
  /// than once and never throws.
  ///
  /// Meant to run unawaited from `main()`: nothing on the first frame depends
  /// on it. A tap that cold-started the app is picked up here and left on
  /// [AppRouting], where the shell finds it once it is built.
  Future<void> init() => _init ??= _initialise();

  Future<void> _initialise() async {
    if (kIsWeb) return;
    try {
      await Firebase.initializeApp();
      _ready = true;
    } catch (e) {
      debugPrint('Push unavailable: $e');
      return;
    }
    try {
      // A tap while GoYo is in the background.
      FirebaseMessaging.onMessageOpenedApp
          .listen(_openTapped, onError: (Object _) {});
      // A tap that launched it.
      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) _openTapped(initial);
    } catch (e) {
      debugPrint('Push tap wiring failed: $e');
    }
  }

  /// Sends a tapped push through the same mapping as the bell, so the two
  /// cannot disagree about where a notification leads.
  ///
  /// A team notice stays where the app opened: the message is the whole point
  /// and there is no screen behind it.
  ///
  /// `ref` names the conversation with us a support push belongs to, and the
  /// server puts it in the data block only for `type` 'support'
  /// (backend/push_service.py:149-159); every other push simply has none, so
  /// reading it unconditionally costs a map lookup and changes nothing.
  ///
  /// It is passed on untouched, unlike `match_id` above. A match id is a
  /// number FCM is forced to send as text, so it is parsed back; a ref is
  /// already the opaque name the server stores, and `AppRouting._openSupport`
  /// deliberately refuses anything that is not a non-empty string rather than
  /// landing somebody in the wrong thread. A `.toString()` here would turn
  /// exactly the values that guard exists to catch into strings that pass it.
  ///
  /// Nothing else is needed for a support tap to reach the shell: the
  /// conversation ref is published on `AppRouting.openSupportRef` by
  /// `openFromNotification` itself, and the tab below is already set for every
  /// target that is not `stay`, support included. Reading the ref back out
  /// here to hand it on would be a second, competing copy of a hand-off that
  /// has already happened.
  void _openTapped(RemoteMessage message) {
    final target = AppRouting.openFromNotification(
      message.data['type']?.toString(),
      message.data['match_id']?.toString(),
      kind: message.data['kind'],
      ref: message.data['ref'],
      tripRef: message.data['trip_ref'],
    );
    if (target != NotificationTarget.stay) {
      AppRouting.openTab.value = target;
    }
  }

  /// [_openTapped], for tests: in production it is reached only from the two
  /// Firebase entry points wired in [_initialise], neither of which can be
  /// driven without a real Firebase app.
  @visibleForTesting
  void openTappedForTest(RemoteMessage message) => _openTapped(message);

  /// Registers this phone for the signed-in account's pushes.
  ///
  /// Called on every cold start while signed in and after every sign-in, so
  /// it is idempotent: a second call joins the first. A launch less than a
  /// day after this token was registered for this session and account posts
  /// nothing ([PushRegistrationMemo]). Only a 200 is remembered, so a failed
  /// attempt is retried on the next launch.
  Future<void> onSignedIn() {
    final running = _signedIn;
    if (running != null) return running;
    final started = _signIn();
    _signedIn = started;
    unawaited(started.whenComplete(() {
      if (identical(_signedIn, started)) _signedIn = null;
    }));
    return started;
  }

  Future<void> _signIn() async {
    final epoch = _epoch;
    await init();
    if (!_ready || epoch != _epoch) return;
    await requestPermissionOnce();
    if (epoch != _epoch) return;
    final deleting = _deleting;
    if (deleting != null) await deleting;
    if (epoch != _epoch) return;
    try {
      final messaging = FirebaseMessaging.instance;
      _tokenRefresh ??= messaging.onTokenRefresh.listen(
        _register,
        onError: (Object _) {},
      );
      // Throws on a phone without Google Play services, which simply cannot
      // receive pushes.
      final token = await messaging.getToken();
      if (epoch != _epoch) return;
      // Checked only now, with the refresh listener above already wired: a
      // token Google rotates later is posted by it whatever this decides.
      // Skipping leaves _registered null, which signOut() already handles.
      if (token != null &&
          await PushRegistrationMemo.isFresh(
            token: token,
            auth: (await AuthService.authHeaders())['Authorization'] ?? '',
            email: await _email(),
          )) {
        return;
      }
      await _register(token);
    } catch (e) {
      debugPrint('Push token unavailable: $e');
    }
  }

  /// Asks for the notification permission once, not on every launch.
  ///
  /// On Android 13+ this is the system's "allow notifications" dialog; below
  /// 13 notifications are on by default and nothing is shown. Asking on every
  /// launch would nag someone who has already said no, and Android stops
  /// showing the dialog after a second refusal anyway — [blockedBySystem] is
  /// how a settings screen can tell them where to switch it back on.
  ///
  /// Only marks the ask as done when Firebase is up, so an install that
  /// updates into a build that has it still gets asked. Waits for [init]
  /// rather than giving up because Firebase is still starting.
  Future<void> requestPermissionOnce() async {
    await init();
    if (!_ready) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_askedKey) ?? false) return;
      // Set before the dialog is awaited (the in-memory copy changes at once),
      // so two calls in quick succession cannot both find it unset and show
      // the dialog twice.
      await prefs.setBool(_askedKey, true);
      await FirebaseMessaging.instance.requestPermission();
    } catch (e) {
      debugPrint('Push permission request failed: $e');
    }
  }

  /// The registration in flight, with the token and the session
  /// (Authorization header) it is for, so [_register] can join it. Cleared
  /// by identity when it lands, and by [signOut].
  ({String token, String auth, Future<void> done})? _registering;

  /// Tells the server where to send this account's pushes.
  ///
  /// Failures are silent: nothing on screen is waiting for it, and only a 200
  /// is remembered, so the next launch registers again. Without a session
  /// there is nobody to register for, so no request is made.
  ///
  /// A call for the token and session already being registered joins that
  /// post rather than sending its own. Every sign-in used to post twice,
  /// ~35 ms apart: sign-out deletes the FCM token, so the next sign-in's
  /// getToken() mints a new one and FCM announces it through onTokenRefresh
  /// as well. The listener _signIn had just wired posted it, and _signIn,
  /// finding the memo not yet written (that post had not come back), posted
  /// the same token again. The server shrugged it off; it was still a wasted
  /// round trip on every sign-in. Another token or session posts on its own.
  Future<void> _register(String? token) async {
    if (token == null || token.isEmpty) return;
    final epoch = _epoch;
    try {
      final auth = await AuthService.authHeaders();
      // Signed out while the session was read: a 200 would be discarded
      // anyway, and a post started now would still be in flight after
      // signOut() cleared _registering, for the sign-in behind it to join.
      if (auth.isEmpty || epoch != _epoch) return;
      final session = auth['Authorization'] ?? '';
      final running = _registering;
      if (running != null &&
          running.token == token &&
          running.auth == session) {
        return running.done;
      }
      final done = _post(token, auth, epoch);
      _registering = (token: token, auth: session, done: done);
      // A block body that returns nothing: whenComplete waits on a Future its
      // callback returns, and one handing back the stored `done` would wait
      // on itself (the ProfileCache trap).
      unawaited(done.whenComplete(() {
        if (identical(_registering?.done, done)) _registering = null;
      }));
      await done;
    } catch (_) {}
  }

  /// The post [_register] calls share. Never throws, so a joiner and the
  /// unawaited whenComplete above have no error to leak.
  Future<void> _post(String token, Map<String, String> auth, int epoch) async {
    try {
      // Read with the session, before the post, so the memo names the
      // account this registration was actually made for.
      final email = await _email();
      // Registered under this session less than a day ago: FCM can raise
      // onTokenRefresh with the token just posted after that post's 200, too
      // late to join it. A rotated token hashes differently and still posts.
      // Checked here, inside the shared post, rather than in _register: an
      // await there would come between its epoch check and _registering.
      if (await PushRegistrationMemo.isFresh(
        token: token,
        auth: auth['Authorization'] ?? '',
        email: email,
      )) {
        return;
      }
      final res = await client.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/push/register'),
        headers: {'Content-Type': 'application/json', ...auth},
        body: jsonEncode({
          'token': token,
          'platform':
              defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
        }),
      ).timeout(const Duration(seconds: 20));
      // Signed out while the post was out: a 200 now belongs to an account
      // that has gone. Kept, it would leave a stale _registered for the next
      // sign-out to unregister instead of the real row, and write the memo
      // into the prefs sign-out has just wiped.
      if (epoch != _epoch) return;
      if (res.statusCode == 200) {
        _registered = (token: token, auth: auth);
        await PushRegistrationMemo.record(
          token: token,
          auth: auth['Authorization'] ?? '',
          email: email,
        );
      }
    } catch (_) {}
  }

  /// [_register], for tests: it is otherwise reached only through Firebase
  /// (_signIn after init(), or the onTokenRefresh listener).
  @visibleForTesting
  Future<void> registerForTest(String token) => _register(token);

  /// The signed-in account, '' when there is none. Part of the memo, so
  /// another account on this phone registers at once.
  static Future<String> _email() async =>
      (await SharedPreferences.getInstance()).getString('user_email') ?? '';

  /// The token this phone last registered, with the session it was
  /// registered under -- kept so [signOut] can take the row off the server.
  ///
  /// Held in memory rather than re-read at sign-out, because sign-out wipes
  /// SharedPreferences, session token included, straight after calling
  /// [signOut]: reading it then would race the wipe.
  ({String token, Map<String, String> auth})? _registered;

  /// Asks the server to forget this phone for the account signing out.
  ///
  /// Sign-out now also calls logout (AuthService.revokeSession), whose token
  /// version bump drops every phone the account registered -- but that call
  /// is fire-and-forget too, and this one names the row directly. Either one
  /// removes this phone's row; a 401 here after the bump is harmless. Best
  /// effort: offline, the row stays, but the token is deleted at Google as
  /// well, so the next send gets UNREGISTERED back and the server prunes it
  /// then.
  Future<void> _unregister(({String token, Map<String, String> auth}) reg) =>
      client
          .post(
            Uri.parse('${ApiConfig.baseUrl}/api/app/push/unregister'),
            headers: {'Content-Type': 'application/json', ...reg.auth},
            body: jsonEncode({'token': reg.token}),
          )
          .timeout(const Duration(seconds: 10))
          .then((_) {}, onError: (Object _) {});

  /// Stops this phone receiving the account's pushes. Fire-and-forget, and
  /// safe when push never came up. Call it on sign-out and on account
  /// deletion, before SharedPreferences is cleared.
  ///
  /// Two steps. The row comes off the server ([_unregister]), so the policy's
  /// "deleted when you sign out" is true of our copy. Then the token is
  /// deleted at Google, which holds even when the first step never arrives:
  /// a sign-out works offline, and the next person to use the phone must
  /// never see the last one's messages. The refresh listener goes too, or a
  /// token minted while nobody is signed in would be posted without a session.
  ///
  /// A sign-out while Firebase is still starting deletes once it is up,
  /// rather than being skipped because it is not up yet. The token outlives
  /// the process, so this starts Firebase itself if nothing has yet.
  void signOut() {
    _epoch++;
    _signedIn = null;
    // A sign-in right behind this posts for itself. Joining the old post
    // would record nothing -- its 200 lands after this epoch -- and the same
    // token and session can come back: a passkey sign-in after an offline
    // sign-out reuses the session token the logout never revoked.
    _registering = null;
    _tokenRefresh?.cancel();
    _tokenRefresh = null;
    final registered = _registered;
    _registered = null;
    // No registration this launch (it failed offline, or one from the last
    // day still stands) does not mean no row: an earlier launch may have
    // made one. The session is read now, before sign-out's prefs.clear() --
    // SharedPreferences is already cached, so this resolves ahead of it --
    // and the token once Firebase is up.
    final session = registered == null ? AuthService.authHeaders() : null;
    // Chained behind any deletion still running: out, in, out, in inside one
    // round trip must not let the first delete land after the second sign-in
    // registered, and kill the token it just sent. The unregister goes first
    // so it names the token while the server still knows it.
    final previous = _deleting ?? Future<void>.value();
    final deleting = previous
        .then((_) => init())
        .then((_) async {
          // Its own try: a failure here must never cost the deleteToken below.
          try {
            var reg = registered;
            if (reg == null && session != null && _ready) {
              final auth = await session;
              final token = await FirebaseMessaging.instance.getToken();
              if (auth.isNotEmpty && token != null && token.isNotEmpty) {
                reg = (token: token, auth: auth);
              }
            }
            if (reg != null) await _unregister(reg);
          } catch (_) {}
        })
        .then((_) async {
          if (_ready) await FirebaseMessaging.instance.deleteToken();
        })
        .catchError((Object _) {});
    _deleting = deleting;
    unawaited(
      deleting.whenComplete(() {
        if (identical(_deleting, deleting)) _deleting = null;
      }),
    );
  }

  /// Whether the system is keeping notifications from being shown.
  ///
  /// True when the permission is denied, including on Android 13+ before it
  /// has been asked for — nothing would be shown then either. Below Android 13
  /// this reads the app's notification switch. Never throws; when the answer
  /// cannot be read it assumes nothing is blocked rather than warn falsely.
  Future<bool> blockedBySystem() async {
    try {
      final status = await Permission.notification.status;
      return status.isDenied || status.isPermanentlyDenied;
    } catch (_) {
      return false;
    }
  }
}
