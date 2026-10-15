/// Security layer for all network + form input.
///
/// This is a drop-in replacement for `package:http/http.dart`: every file
/// that did `import 'package:http/http.dart' as http;` now imports this
/// instead, so `http.get`, `http.post`, `http.Response`,
/// `http.MultipartRequest`, etc. keep working — but every request goes
/// through a single client that attaches the session token, enforces TLS
/// validation, records latency, and gives every call a deadline.
///
/// It used to say "with SSL certificate pinning" here. The machinery is
/// present and correct, but `_pinnedSha256` is deliberately empty (see the
/// long note below it), so pinning enforces nothing today. A reviewer reading
/// only this paragraph would have been told the opposite of the truth, and
/// release notes must not claim it either.
///
/// It also exposes [InputSanitizer] / [UsernameInputFormatter] so form
/// fields validate and clean input before it ever leaves the device.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'load_state.dart';
import 'telemetry_service.dart';

// Re-export the http API so call sites keep `http.Response`,
// `http.MultipartRequest`, `http.MultipartFile`, etc. The request verbs are
// hidden and re-implemented below so they route through the pinned client.
export 'package:http/http.dart'
    hide get, post, put, delete, patch, head, read, readBytes;

/// SHA-256 fingerprints of the leaf (or intermediate) certificates we trust
/// for the production HTTPS host. Pinning is enforced only for `https://`
/// requests whose host has an entry here; anything else (the local
/// `http://127.0.0.1:8000` dev backend) is passed through untouched, so the
/// pin is dormant in development and active in production.
///
/// DELIBERATELY EMPTY, and read this before filling it in.
///
/// The production API is api.goyonders.com behind Caddy, which uses Let's
/// Encrypt. Those certificates rotate roughly every sixty days. A pinned LEAF
/// fingerprint in a shipped build therefore stops working on a schedule, and
/// every traveller who has not updated the app is locked out of GoYo entirely
/// until they do -- a self-inflicted outage nobody can push a fix for.
///
/// Ordinary TLS validation is fully enforced either way: `withTrustedRoots`
/// is on and `badCertificateCallback` returns false, so an invalid, expired
/// or wrong-host certificate is already refused. Pinning is an EXTRA check,
/// not the thing keeping the connection safe.
///
/// If it is wanted later, pin the ISRG intermediate rather than the leaf, ship
/// at least two fingerprints so a rotation has somewhere to land, and have a
/// way to turn it off remotely before the first build goes out.
///
///     openssl s_client -connect api.goyonders.com:443 -servername api.goyonders.com ///       | openssl x509 -noout -fingerprint -sha256
const Map<String, List<String>> _pinnedSha256 = {
  // 'api.goyonders.com': [
  //   'AA:BB:CC:...:FF',   // intermediate, not leaf -- see above
  // ],
};

/// The one HTTP client the whole app uses. Public so the few multipart
/// upload sites can do `http.pinnedClient.send(request)` (a bare
/// `request.send()` would bypass pinning by spinning up its own client).
final http.Client pinnedClient = _buildPinnedClient();

http.Client _buildPinnedClient() {
  // withTrustedRoots stays on so ordinary TLS validation (expiry, chain,
  // hostname) still runs; the pin is an *additional* check on top.
  // Neither timeout was set, and neither is the same as the per-request
  // deadline in kRequestTimeout: these cover the TCP/TLS handshake and an idle
  // keep-alive socket. A network handover mid-handshake left a request that
  // never resolved and never threw.
  //
  // The cascade cannot continue past badCertificateCallback -- the `=> false`
  // lambda body would swallow it -- so these are set as plain statements.
  final inner = HttpClient();
  inner.badCertificateCallback =
      (cert, host, port) => false; // never accept invalid certs
  inner.connectionTimeout = const Duration(seconds: 15);
  inner.idleTimeout = const Duration(seconds: 30);

  final client = IOClient(inner);
  return _PinningClient(client);
}

/// Wraps an [IOClient] and verifies the server certificate fingerprint for
/// pinned hosts on every request.
class _PinningClient extends http.BaseClient {
  final IOClient _inner;
  _PinningClient(this._inner);

  bool _isPinnedHost(Uri url) =>
      url.scheme == 'https' && _pinnedSha256.containsKey(url.host);

  /// Only our own backend — never OpenStreetMap, Nominatim, OSRM or Google.
  /// Leaking the session token to a third party would be worse than the hole
  /// it was added to close.
  static final String _apiHost = Uri.parse(ApiConfig.baseUrl).host;

  bool _isOwnApi(Uri url) => url.host == _apiHost;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // The backend refuses any request that names an email it cannot tie to a
    // session, so the token rides along automatically rather than each of the
    // ~100 call sites remembering to attach it. An explicit header wins.
    //
    // [used] is the token this request carries, attached here or explicitly,
    // so a 401 can name which token was refused (see reportRejectedSession).
    String? used;
    if (_isOwnApi(request.url)) {
      final explicit = request.headers.entries
          .where((h) => h.key.toLowerCase() == 'authorization')
          .map((h) => h.value)
          .firstOrNull;
      if (explicit == null) {
        final prefs = await SharedPreferences.getInstance();
        final token = prefs.getString('session_token') ?? '';
        if (token.isNotEmpty) {
          request.headers['Authorization'] = 'Bearer $token';
          used = token;
        }
      } else if (explicit.toLowerCase().startsWith('bearer ')) {
        used = explicit.substring(7).trim();
      }
    }
    if (_isPinnedHost(request.url)) {
      await _verifyPin(request.url);
    }
    // Every request in the app funnels through here, which makes it the one
    // place API latency can be measured without touching ~100 call sites.
    // recordApiCall templates the path before storing it — GoYo URLs carry the
    // account email, so the raw path must never be what gets reported.
    final watch = Stopwatch()..start();
    try {
      final response = await _inner.send(request);
      TelemetryService.instance
          .recordApiCall(request.url, watch.elapsedMilliseconds, response.statusCode);
      reportRejectedSession(request.url, response.statusCode, used);
      return response;
    } catch (e) {
      // By cause, not type: release builds obfuscate type names, and a
      // month of production failures read `_dIa`, `_pJa`, `_ZIa`.
      TelemetryService.instance.recordApiCall(
          request.url, watch.elapsedMilliseconds, null,
          error: transportFailureName(e));
      rethrow;
    }
  }

  /// Opens a raw TLS connection and checks the leaf certificate's SHA-256
  /// against the allowlist before the real request is allowed to proceed.
  Future<void> _verifyPin(Uri url) async {
    final allowed = _pinnedSha256[url.host]!
        .map((f) => f.replaceAll(':', '').toLowerCase())
        .toSet();
    final probe = HttpClient();
    try {
      X509Certificate? seen;
      probe.badCertificateCallback = (cert, host, port) {
        seen = cert;
        return false; // don't trust here; validity is enforced on the real send
      };
      try {
        final req = await probe
            .getUrl(Uri(scheme: 'https', host: url.host, port: url.port, path: '/'));
        final resp = await req.close();
        seen = resp.certificate ?? seen;
        await resp.drain<void>();
      } on HandshakeException {
        // Invalid chain — `seen` was captured in the callback above.
      }
      final cert = seen;
      if (cert == null) {
        throw const CertificatePinException('No server certificate presented');
      }
      final fingerprint = sha256.convert(cert.der).toString().toLowerCase();
      if (!allowed.contains(fingerprint)) {
        throw CertificatePinException(
            'Certificate for ${url.host} is not pinned (got $fingerprint)');
      }
    } finally {
      probe.close(force: true);
    }
  }

  @override
  void close() => _inner.close();
}

/// Told when our own API refuses a session token, with that token.
///
/// The app counts itself signed in while it holds an email and never looked
/// at the token, so a token the server had stopped accepting -- 30 days old,
/// with nothing to renew it -- left every account screen failing for good.
/// Home called it a connection problem, and only a reinstall got three
/// testers back in (October 2026). SessionGuard sets this; secure_http only
/// reports, because one 401 is not proof the session is over.
void Function(String token)? onSessionRejected;

/// Passes a 401 from our own API to [onSessionRejected], if the request
/// carried a token. Not the auth routes' own answers: a refresh's 401 is how
/// SessionGuard learns the verdict, and a logout of a dead token is already
/// the end, so reporting either would loop. Public for tests.
@visibleForTesting
void reportRejectedSession(Uri url, int status, String? token) {
  if (status != 401 || token == null || token.isEmpty) return;
  if (url.host != _PinningClient._apiHost) return;
  if (url.path.startsWith('/api/auth/')) return;
  onSessionRejected?.call(token);
}

/// Thrown when a pinned host presents a certificate we don't recognise —
/// treated as a hard network failure (possible man-in-the-middle).
class CertificatePinException implements Exception {
  final String message;
  const CertificatePinException(this.message);
  @override
  String toString() => 'CertificatePinException: $message';
}

// ── Pinned request verbs (mirror package:http top-level functions) ───────────

/// How long any single request may take before it is abandoned.
///
/// Nothing here had a deadline: 76 of the app's 90 request sites relied on the
/// socket eventually giving up, which on a stalled connection it may never do.
/// The damage was not slowness, it was the state left behind -- trip
/// generation kept `_generating` true forever, so "Rebuilding your trip…" span
/// with Generate, Next and Back all disabled and the wizard unusable until the
/// app was force-killed. Deleting an account showed nothing at all.
///
/// Generous, because these are real mobile connections and a trip build is a
/// genuinely slow request; the point is that it ENDS.
const Duration kRequestTimeout = Duration(seconds: 30);

/// Trip planning talks to three unmetered public services (OSRM, Overpass,
/// Nominatim) before it answers, and a cold build legitimately takes ~10s.
const Duration kSlowRequestTimeout = Duration(seconds: 60);

Future<http.Response> get(Uri url,
        {Map<String, String>? headers, Duration? timeout}) =>
    pinnedClient.get(url, headers: headers).timeout(timeout ?? kRequestTimeout);

Future<http.Response> post(Uri url,
        {Map<String, String>? headers,
        Object? body,
        Encoding? encoding,
        Duration? timeout}) =>
    pinnedClient
        .post(url, headers: headers, body: body, encoding: encoding)
        .timeout(timeout ?? kRequestTimeout);

Future<http.Response> put(Uri url,
        {Map<String, String>? headers,
        Object? body,
        Encoding? encoding,
        Duration? timeout}) =>
    pinnedClient
        .put(url, headers: headers, body: body, encoding: encoding)
        .timeout(timeout ?? kRequestTimeout);

Future<http.Response> delete(Uri url,
        {Map<String, String>? headers,
        Object? body,
        Encoding? encoding,
        Duration? timeout}) =>
    pinnedClient
        .delete(url, headers: headers, body: body, encoding: encoding)
        .timeout(timeout ?? kRequestTimeout);

Future<http.Response> patch(Uri url,
        {Map<String, String>? headers,
        Object? body,
        Encoding? encoding,
        Duration? timeout}) =>
    pinnedClient
        .patch(url, headers: headers, body: body, encoding: encoding)
        .timeout(timeout ?? kRequestTimeout);

// ── Client-side input sanitization / validation ─────────────────────────────

/// Cleans and validates user input before it is sent to the backend (which
/// sanitizes again — defence in depth).
class InputSanitizer {
  static final RegExp _scriptTag =
      RegExp(r'<\s*/?\s*script\b[^>]*>?', caseSensitive: false, dotAll: true);
  static final RegExp _control = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');
  static final RegExp _username = RegExp(r'^[A-Za-z0-9_]{3,30}$');
  static final RegExp _email =
      RegExp(r'^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$');

  /// Strip `<script>` tags and control characters from free text.
  static String clean(String value) {
    var out = value.replaceAll(_control, '');
    while (true) {
      final stripped = out.replaceAll(_scriptTag, '');
      if (stripped == out) return out;
      out = stripped;
    }
  }

  /// username: letters, numbers and `_` only (3–30 chars).
  static bool isValidUsername(String value) => _username.hasMatch(value.trim());

  static bool isValidEmail(String value) =>
      _email.hasMatch(value.trim().toLowerCase());
}

/// TextField formatter that only lets a username's allowed characters
/// (letters, numbers, `_`) be typed at all — a space or symbol just won't
/// appear. Attach with `inputFormatters: [UsernameInputFormatter()]`.
class UsernameInputFormatter extends TextInputFormatter {
  final _allowed = RegExp(r'[A-Za-z0-9_]');

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final filtered =
        newValue.text.split('').where((c) => _allowed.hasMatch(c)).join();
    if (filtered == newValue.text) return newValue;
    // Keep the caret sensible after stripping disallowed characters.
    return TextEditingValue(
      text: filtered,
      selection: TextSelection.collapsed(offset: filtered.length),
    );
  }
}

/// Formatter that blocks the `<` and `>` characters (so a `script` tag can
/// never be typed into a plain text field) while leaving normal punctuation
/// alone. Use for names/addresses/bios.
class NoMarkupInputFormatter extends TextInputFormatter {
  final _markup = RegExp(r'[<>]');

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    if (!_markup.hasMatch(newValue.text)) return newValue;
    final filtered = newValue.text.replaceAll(_markup, '');
    return TextEditingValue(
      text: filtered,
      selection: TextSelection.collapsed(offset: filtered.length),
    );
  }
}
