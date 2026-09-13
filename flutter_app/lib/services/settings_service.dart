import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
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
    // isEnabledCached, which is what proximity_alert_service actually reads,
    // reads the stored value. So the app told the traveller their change had
    // failed and then behaved as though it had worked: nearby-spot alerts went
    // silently dead while the screen said they were on.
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

  /// Synchronous-friendly cached read (used by proximity/in-app gates).
  static Future<bool> isEnabledCached(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefKeys[key]!) ?? true;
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

  /// Records the current sign-in / app open in the device history. Best
  /// effort: attaches coordinates only if location permission was already
  /// granted (never prompts here).
  Future<void> recordLoginEvent() async {
    final email = await _email();
    if (email == null) return;
    double? lat, lon;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.always ||
          perm == LocationPermission.whileInUse) {
        final pos = await Geolocator.getLastKnownPosition() ??
            await Geolocator.getCurrentPosition(
              locationSettings:
                  const LocationSettings(accuracy: LocationAccuracy.low),
            );
        lat = pos.latitude;
        lon = pos.longitude;
      }
    } catch (_) {}
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/login-events'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'device_name': await deviceName(),
          'lat': ?lat,
          'lon': ?lon,
        }),
      );
    } catch (_) {}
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
