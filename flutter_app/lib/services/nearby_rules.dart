/// The rules Offline Nearby enforces, on this phone, with no server.
///
/// Pure on purpose: no Flutter, no Bluetooth, no storage. The mesh service
/// asks these at every point a packet comes in or a message goes out, and the
/// tests can check every case without a radio.
///
/// The shape of it:
///  * a mode decides who can see you at all (Invisible: nobody);
///  * a person becomes a connection only by accepting a request, and only
///    connections can message each other;
///  * a request is short, rate-limited, expires, and a decline is final for a
///    month -- nothing reopens by itself.
///
/// Identity on today's link is the node id: the hash of a phone's X25519 key,
/// with each link keyed by static-static Diffie-Hellman. A stranger who copies
/// a connection's nickname still cannot pass as them without that private
/// key. Secure Nearby PR 2 replaces this with signed, Noise-authenticated
/// identities; these rules stay.
library;

/// How visible this phone is. Invisible is the default and the safe state.
enum NearbyMode {
  /// Nobody can find you -- connections included. The radio only scans
  /// passively for a count of phones around; it never links or identifies.
  invisible,

  /// Anyone nearby sees your nickname and can send you one short request.
  discoverable,

  /// Only accepted connections can find and message you. Your phone links,
  /// but its handshake carries no nickname, so a stranger sees an unnamed
  /// phone it does not list.
  trusted;

  /// Whether the phone advertises itself so others can link to it.
  bool get advertises => this != NearbyMode.invisible;

  /// Whether the phone opens links to the phones it finds.
  bool get links => this != NearbyMode.invisible;

  /// Whether the handshake carries the nickname.
  bool get sharesName => this == NearbyMode.discoverable;
}

/// What becomes of a message from someone.
enum InboundVerdict { deliver, request, drop }

/// Decide the fate of a message (or a request) from one person.
///
/// A blocked person is dropped whatever the mode, and gets no sign of it.
/// A connection is delivered while this phone is visible at all. A stranger
/// is only ever a request -- never a conversation -- and only while this
/// phone is Discoverable; Trusted drops strangers silently.
InboundVerdict inboundFor({
  required NearbyMode mode,
  required bool isConnection,
  required bool isBlocked,
}) {
  if (isBlocked || mode == NearbyMode.invisible) return InboundVerdict.drop;
  if (isConnection) return InboundVerdict.deliver;
  return mode == NearbyMode.discoverable
      ? InboundVerdict.request
      : InboundVerdict.drop;
}

/// The longest intro a request may carry. Long enough to say who you are and
/// why; too short to be the conversation itself.
const int requestMaxChars = 140;
const int maxPendingRequests = 20;
const int maxRequestsPerWindow = 5;
const Duration requestWindow = Duration(minutes: 10);
const Duration declineHolds = Duration(days: 30);
const Duration requestLives = Duration(hours: 72);
const Duration requestToSamePerson = Duration(hours: 24);
const int maxRequestsSentPerHour = 10;
const Duration discoverableFor = Duration(minutes: 60);

enum RequestDecision {
  admit,
  empty,
  tooLong,
  duplicate,
  declined,
  full,
  tooMany,
}

/// Whether an incoming request may join the Message Requests list.
///
/// Checked in this order, so the cheapest refusal wins. Everything but
/// [RequestDecision.admit] is dropped without a word to the sender: telling
/// them which limit they hit tells a pest what to wait for.
RequestDecision admitRequest({
  required String text,
  required bool alreadyPending,
  required DateTime? declinedAt,
  required int pendingCount,
  required List<DateTime> recentArrivals,
  required DateTime now,
}) {
  final t = text.trim();
  if (t.isEmpty) return RequestDecision.empty;
  if (t.runes.length > requestMaxChars) return RequestDecision.tooLong;
  if (alreadyPending) return RequestDecision.duplicate;
  if (declinedAt != null && now.difference(declinedAt) < declineHolds) {
    return RequestDecision.declined;
  }
  if (pendingCount >= maxPendingRequests) return RequestDecision.full;
  final windowStart = now.subtract(requestWindow);
  if (recentArrivals.where((t) => t.isAfter(windowStart)).length >=
      maxRequestsPerWindow) {
    return RequestDecision.tooMany;
  }
  return RequestDecision.admit;
}

/// Whether this phone may send a request now: once per person a day, and no
/// more than [maxRequestsSentPerHour] in all.
bool canSendRequest({
  required DateTime? lastToThem,
  required int sentLastHour,
  required DateTime now,
}) {
  if (sentLastHour >= maxRequestsSentPerHour) return false;
  return lastToThem == null ||
      now.difference(lastToThem) >= requestToSamePerson;
}

/// A request (either way) lapses after [requestLives] and is not renewed.
bool isExpired(DateTime at, DateTime now) =>
    now.difference(at) > requestLives;

/// How long Discoverable has left; zero once it should fall back to Trusted.
Duration discoverableLeft(DateTime since, DateTime now) {
  final left = discoverableFor - now.difference(since);
  return left.isNegative ? Duration.zero : left;
}
