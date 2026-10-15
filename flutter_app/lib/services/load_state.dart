import 'dart:async';
import 'dart:io';

/// Why a load finished with nothing to show.
///
/// The most repeated defect in this app is a network failure presented to the
/// traveller as a fact about the world. Cold-started in airplane mode, Home
/// said "No highlights right now. Check back soon!". Searching Paris with no
/// signal said "No places match your search" and "0 spots". Connect said "No
/// more travellers right now", Chats said "No matches yet", and the blocked
/// list -- a safety screen -- said "You haven't blocked anyone".
///
/// Every one of those is the app reporting a question it never got to ask.
///
/// A loader has three outcomes, not two: loaded, genuinely empty, and failed.
/// [LoadOutcome] is the third one, so a screen can tell the difference and
/// offer a retry instead of a shrug.
enum LoadFailure {
  /// No usable connection: DNS failed, the socket was refused, or the request
  /// ran out of time.
  offline,

  /// We reached the server and it could not answer.
  server,

  /// The session is no longer valid.
  unauthorized,
}

class LoadOutcome {
  final LoadFailure? failure;
  const LoadOutcome.ok() : failure = null;
  const LoadOutcome.failed(this.failure);

  bool get ok => failure == null;

  /// One sentence naming what went wrong, never a claim about the content.
  String get message {
    switch (failure) {
      case LoadFailure.offline:
        return "You're offline — connect and try again.";
      case LoadFailure.server:
        return "GoYo couldn't load that just now. Try again in a moment.";
      case LoadFailure.unauthorized:
        return 'Please sign in again to continue.';
      case null:
        return '';
    }
  }
}

/// Classify a thrown network error without leaking its text to the traveller.
///
/// Fourteen screens rendered the raw exception instead, so offline a tester
/// saw the whole of `ClientException with SocketException: Failed host lookup:
/// 'api.goyonders.com' (OS Error: No address associated with hostname, errno =
/// 7), uri=https://…`. On the account-deletion screen -- the one Play reviews
/// -- it read "Error: Exception: Failed to submit request".
LoadFailure classifyError(Object error) {
  if (error is SocketException || error is TimeoutException) {
    return LoadFailure.offline;
  }
  if (error is HandshakeException) return LoadFailure.server;
  final text = error.toString();
  if (text.contains('SocketException') ||
      text.contains('Failed host lookup') ||
      text.contains('Connection closed') ||
      text.contains('Connection refused') ||
      text.contains('TimeoutException')) {
    return LoadFailure.offline;
  }
  return LoadFailure.server;
}

/// A readable name for a request that never got an answer, for telemetry.
///
/// Telemetry used to record the exception's runtimeType, which release builds
/// obfuscate: production's failed calls read `_dIa`, `_pJa` and `_ZIa` -- 736
/// rows in the month to 2026-10-15, none of which could be told from another,
/// so "was it DNS, TLS or a timeout?" had no answer when it mattered. The
/// message text is not obfuscated, so this matches on that; the lookup check
/// comes first because package:http wraps a SocketException in a
/// ClientException whose text still names it.
String transportFailureName(Object error) {
  final text = error.toString();
  // By text: secure_http defines it and imports this file.
  if (text.startsWith('CertificatePinException')) return 'pin';
  if (text.contains('Failed host lookup')) return 'dns';
  if (error is TimeoutException || text.contains('TimeoutException')) {
    return 'timeout';
  }
  if (error is TlsException || text.contains('HandshakeException')) {
    return 'tls';
  }
  if (text.contains('Connection refused')) return 'refused';
  if (text.contains('Connection closed') ||
      text.contains('Connection reset')) {
    return 'closed';
  }
  if (error is SocketException || text.contains('SocketException')) {
    return 'socket';
  }
  return 'other';
}

/// Classify a response the server did answer.
LoadFailure classifyStatus(int statusCode) {
  if (statusCode == 401 || statusCode == 403) return LoadFailure.unauthorized;
  return LoadFailure.server;
}
