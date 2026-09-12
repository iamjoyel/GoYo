import 'dart:convert';

/// A response body as a JSON object, or null when it is not one.
///
/// Decoding a response body has to be a question, not an assumption. Two
/// completion paths — the Explore map's and the shared spot sheet's — called
/// `json.decode(response.body)` BEFORE checking the status code. A 500 answers
/// with an HTML error page, so the decode threw a `FormatException`, and the
/// catch that caught it was the store-and-forward branch, commented "No
/// network (hill top, dead zone)".
///
/// The consequence was not a wrong error message. The claim was queued for
/// later and the spot was ticked locally; the next sync replayed it, got the
/// server's same rejection, and quietly un-ticked it. The traveller watched a
/// green tick appear at the summit and disappear minutes later with nothing
/// said. A server that answers is not a dead zone.
Map<String, dynamic>? decodeJsonMap(String body) {
  try {
    final decoded = json.decode(body);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}

/// The `detail` string an API error carries, or '' when there isn't one.
String detailFrom(String body) =>
    (decodeJsonMap(body)?['detail'] ?? '').toString();
