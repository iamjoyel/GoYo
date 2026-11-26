import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'account_identity.dart';
import 'secure_http.dart' as http;
import 'json_body.dart';
import 'load_state.dart';

/// Backing service for Account Settings: username change (1/month),
/// notification preferences, and the read-only device/login history.
class SettingsService {
  SettingsService._();
  static final SettingsService instance = SettingsService._();

  Future<String?> _email() async {
    final prefs = await SharedPreferences.getInstance();
    final e = prefs.getString('user_email');
    return (e != null && e.isNotEmpty) ? e : null;
  }

  // ── Username (once every 30 days) ──────────────────────────────────────

  Future<Map<String, dynamic>?> usernameStatus() async {
    final email = await _email();
    if (email == null) return null;
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/app/user/${Uri.encodeComponent(email)}/username-status'));
      if (res.statusCode == 200) {
        return Map<String, dynamic>.from(jsonDecode(res.body));
      }
    } catch (_) {}
    return null;
  }

  /// Returns (ok, message). On success the new username is cached locally.
  Future<(bool, String)> changeUsername(String newName) async {
    final email = await _email();
    if (email == null) return (false, 'Not signed in');
    try {
      final res = await http.put(
        Uri.parse(
            '${ApiConfig.baseUrl}/api/app/user/${Uri.encodeComponent(email)}/username'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'user_name': newName}),
      );
      // Status first. Decoding an HTML 500 page threw a FormatException that
      // the catch below reported as "Network error" -- misdiagnosing a server
      // fault as a connection fault, on a screen whose whole job is to tell
      // the traveller why their change did not stick.
      if (res.statusCode == 200) {
        final prefs = await SharedPreferences.getInstance();
        final body = decodeJsonMap(res.body);
        await prefs.setString('user_name', body?['user_name'] ?? newName);
        return (true, 'Username updated');
      }
      final detail = detailFrom(res.body);
      return (
        false,
        detail.isNotEmpty ? detail : 'Could not update username',
      );
    } catch (e) {
      return (false, LoadOutcome.failed(classifyError(e)).message);
    }
  }

  // ── Notification preferences ───────────────────────────────────────────

  static const _prefKeys = {
    'in_app': 'notif_in_app',
    'device': 'notif_device',
    'email': 'notif_email',
    'offers': 'notif_offers',
  };

  /// Loads prefs from the backend, caching them locally so other parts of
  /// the app (e.g. proximity alerts) can read them synchronously-ish.
  Future<Map<String, bool>> notificationPrefs() async {
    final email = await _email();
    final prefs = await SharedPreferences.getInstance();
    final cached = <String, bool>{
      for (final k in _prefKeys.keys)
        k: prefs.getBool(_prefKeys[k]!) ?? true,
    };
    if (email == null) return cached;
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/app/user/${Uri.encodeComponent(email)}/notification-prefs'));
      if (res.statusCode == 200) {
        final data = Map<String, dynamic>.from(jsonDecode(res.body));
        final result = <String, bool>{};
        for (final k in _prefKeys.keys) {
          final v = data[k] == true;
          result[k] = v;
          await prefs.setBool(_prefKeys[k]!, v);
        }
        return result;
      }
    } catch (_) {}
    return cached;
  }

  Future<bool> setNotificationPref(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    final previous = prefs.getBool(_prefKeys[key]!);
    await prefs.setBool(_prefKeys[key]!, value); // optimistic local cache
    final email = await _email();
    if (email == null) return true;

    // Put the local copy back when the server refuses it.
    //
    // It never was. notification_settings_page flips the Switch back and says
    // "Could not save", but the stored value stayed at the new setting -- and
    // the stored value is what proximity_alert_service actually reads. So the
    // app told the traveller their change had failed and then behaved as
    // though it had worked: nearby-spot alerts went silently dead while the
    // screen said they were on.
    Future<void> rollBack() async {
      if (previous == null) {
        await prefs.remove(_prefKeys[key]!);
      } else {
        await prefs.setBool(_prefKeys[key]!, previous);
      }
    }

    try {
      final res = await http.put(
        Uri.parse(
            '${ApiConfig.baseUrl}/api/app/user/${Uri.encodeComponent(email)}/notification-prefs'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({key: value}),
      );
      if (res.statusCode == 200) return true;
      await rollBack();
      return false;
    } catch (_) {
      await rollBack();
      return false;
    }
  }

  // ── Device / login history ─────────────────────────────────────────────

  /// A human device name like "OnePlus AC2001" / "iPhone 15".
  Future<String> deviceName() async {
    final info = DeviceInfoPlugin();
    try {
      if (Platform.isAndroid) {
        final a = await info.androidInfo;
        final brand = a.manufacturer.isNotEmpty ? a.manufacturer : a.brand;
        final label = '${_cap(brand)} ${a.model}'.trim();
        return label.isEmpty ? 'Android device' : label;
      } else if (Platform.isIOS) {
        final i = await info.iosInfo;
        return i.utsname.machine.isNotEmpty ? i.name : 'iPhone';
      }
    } catch (_) {}
    return 'This device';
  }

  String _cap(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  /// The client the login event posts through, swappable for tests as
  /// `AuthService.client` is. In production it is the one pinned client every
  /// other call already goes through. `late` so it is built on first use, not
  /// with [instance]: tests swap it before it is ever read.
  @visibleForTesting
  late http.Client client = http.pinnedClient;

  /// The recording under way, if any. A sign-in records itself and then bumps
  /// AuthSync, and `_checkAuth` asks for an app open moments later; that ask
  /// lands here and adds nothing. Before this, every sign-in was two rows.
  Future<void>? _recording;

  /// Whose event [_recording] is, as its session (AccountIdentity.session).
  /// Joining is only for the same account: a
  /// sign-out and a different sign-in can both fall inside one recording's
  /// location lookup and post, and joining that would leave the new
  /// account's sign-in unrecorded.
  String? _recordingFor;

  /// Records the current sign-in / app open in the device history. Best
  /// effort: attaches coordinates only if location permission was already
  /// granted (never prompts here).
  ///
  /// Real sign-ins call this and are always recorded; launches go through
  /// [recordAppOpen]. A call while the same account's recording is in
  /// flight joins it.
  Future<void> recordLoginEvent() async {
    final email = await _email();
    if (email == null) return;
    // By session, not address (AccountIdentity.session): another account
    // given this address since records its own sign-in rather than joining
    // the previous account's.
    final session =
        AccountIdentity.session(await SharedPreferences.getInstance());
    final inFlight = _recording;
    if (inFlight != null && _recordingFor == session) return inFlight;
    final run = _record(email, session);
    _recording = run;
    _recordingFor = session;
    try {
      await run;
    } finally {
      // By identity: an older account's recording landing late must not
      // release the newer one that has taken its place.
      if (identical(_recording, run)) {
        _recording = null;
        _recordingFor = null;
      }
    }
  }

  Future<void> _record(String email, String session) async {
    double? lat, lon;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.always ||
          perm == LocationPermission.whileInUse) {
        final pos = await Geolocator.getLastKnownPosition() ??
            await Geolocator.getCurrentPosition(
              // Bounded: at launch this competes with Home's own location
              // lookup, and with no limit a phone without a fix held the event
              // (and now the in-flight recording a sign-in joins) until one
              // came. Past the limit the event goes out without a place.
              locationSettings: const LocationSettings(
                  accuracy: LocationAccuracy.low,
                  timeLimit: Duration(seconds: 10)),
            );
        lat = pos.latitude;
        lon = pos.longitude;
      }
    } catch (_) {}
    try {
      final res = await client.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/login-events'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'device_name': await deviceName(),
          'lat': ?lat,
          'lon': ?lon,
        }),
      ).timeout(http.kRequestTimeout);
      // Stamped only once the server has the row, so a failed post leaves the
      // next launch due rather than silent for 12 hours. Sign-out's
      // `prefs.clear()` takes the stamp with it. Only the account still
      // signed in is stamped: a 200 landing after that clear would otherwise
      // stamp the next account, quieting its launches for up to 12 hours
      // even if its own sign-in event failed.
      if (res.statusCode == 200) {
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getString('user_email') == email &&
            AccountIdentity.session(prefs) == session) {
          await prefs.setInt(
              'login_event_at', DateTime.now().millisecondsSinceEpoch);
        }
      }
    } catch (_) {}
  }

  /// How often a plain app open is recorded. Every launch used to post one: a
  /// row in Login & security's device history and a location lookup per open,
  /// burying the sign-ins the history exists to show. Decided: real sign-ins
  /// always, app opens at most once every 12 hours per phone.
  static const Duration _appOpenEvery = Duration(hours: 12);

  /// Records this launch, unless an event was recorded in the last 12 hours
  /// or one is in flight -- after a sign-in, `_checkAuth` finds the sign-in's
  /// own recording still under way or freshly stamped.
  Future<void> recordAppOpen() async {
    if (_recording != null) return;
    final prefs = await SharedPreferences.getInstance();
    if (!appOpenDue(prefs.getInt('login_event_at'), DateTime.now())) return;
    await recordLoginEvent();
  }

  /// Whether a launch at [now] is due an event, given the last stamp
  /// ([lastMs], epoch ms, null if none). A stamp more than an hour AHEAD of
  /// [now] means the clock was moved back; trusting it would silence launches
  /// until the clock caught up, so it counts as due. Within the hour is drift.
  @visibleForTesting
  static bool appOpenDue(int? lastMs, DateTime now) {
    if (lastMs == null) return true;
    final since = now.difference(DateTime.fromMillisecondsSinceEpoch(lastMs));
    if (since >= _appOpenEvery) return true;
    return -since > const Duration(hours: 1);
  }

  Future<List<Map<String, dynamic>>> loginEvents() async {
    final email = await _email();
    if (email == null) return [];
    try {
      final res = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/api/app/users/${Uri.encodeComponent(email)}/login-events'));
      if (res.statusCode == 200) {
        return (jsonDecode(res.body)['events'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}
    return [];
  }
}
