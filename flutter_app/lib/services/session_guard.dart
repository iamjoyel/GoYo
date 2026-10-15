import 'dart:convert';

/// What a session token says about itself: whose it is, at which version,
/// and when it ends.
///
/// Read from the token's own payload -- a JWT's middle part is plain base64
/// JSON -- so the phone can tell when its session runs out without asking.
/// The signature is NOT checked: that is the server's job, and nothing here
/// grants anything. It only decides when to ask the server.
class SessionClaims {
  const SessionClaims(this.sub, this.tv, this.expires);

  final String sub;
  final int tv;

  /// UTC.
  final DateTime expires;
}

/// [token]'s claims, or null for anything that is not a readable token.
SessionClaims? readSessionClaims(String token) {
  try {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    if (payload is! Map) return null;
    final exp = payload['exp'];
    if (exp is! num) return null;
    final tv = payload['tv'];
    return SessionClaims(
      (payload['sub'] ?? '').toString(),
      tv is num ? tv.toInt() : 0,
      DateTime.fromMillisecondsSinceEpoch((exp * 1000).round(), isUtc: true),
    );
  } catch (_) {
    return null;
  }
}
