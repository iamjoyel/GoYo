import 'package:flutter_app/services/nearby_rules.dart';
import 'package:flutter_test/flutter_test.dart';

/// The rules Offline Nearby enforces on this phone, with no server: who may
/// see you, who may message you, and how a stranger becomes a connection.
///
/// Every new conversation starts as a request and opens only when accepted;
/// a decline or an expiry never reopens by itself; Invisible means nobody.
void main() {
  final now = DateTime(2026, 10, 23, 12);

  group('what each mode does with the radio', () {
    test('Invisible neither advertises nor links nor shares a name', () {
      expect(NearbyMode.invisible.advertises, isFalse);
      expect(NearbyMode.invisible.links, isFalse);
      expect(NearbyMode.invisible.sharesName, isFalse);
    });

    test('Trusted advertises and links but never shares the nickname', () {
      expect(NearbyMode.trusted.advertises, isTrue);
      expect(NearbyMode.trusted.links, isTrue);
      expect(NearbyMode.trusted.sharesName, isFalse);
    });

    test('Discoverable is the only mode that shares the nickname', () {
      expect(NearbyMode.discoverable.advertises, isTrue);
      expect(NearbyMode.discoverable.links, isTrue);
      expect(NearbyMode.discoverable.sharesName, isTrue);
    });
  });

  group('an incoming message', () {
    InboundVerdict v(NearbyMode m, {bool connection = false, bool blocked = false}) =>
        inboundFor(mode: m, isConnection: connection, isBlocked: blocked);

    test('from a connection is delivered when Bluetooth is visible', () {
      expect(v(NearbyMode.trusted, connection: true), InboundVerdict.deliver);
      expect(v(NearbyMode.discoverable, connection: true), InboundVerdict.deliver);
    });

    test('from a stranger is only ever a request, and only when Discoverable', () {
      expect(v(NearbyMode.discoverable), InboundVerdict.request);
      expect(v(NearbyMode.trusted), InboundVerdict.drop);
    });

    test('Invisible takes nothing, not even from a connection', () {
      expect(v(NearbyMode.invisible, connection: true), InboundVerdict.drop);
      expect(v(NearbyMode.invisible), InboundVerdict.drop);
    });

    test('a blocked person is dropped whatever the mode', () {
      for (final m in NearbyMode.values) {
        expect(v(m, connection: true, blocked: true), InboundVerdict.drop);
      }
    });
  });

  group('admitting a request', () {
    RequestDecision admit({
      String text = 'Hi, are you also heading to the falls?',
      bool pending = false,
      DateTime? declinedAt,
      int pendingCount = 0,
      List<DateTime> recent = const [],
    }) =>
        admitRequest(
          text: text,
          alreadyPending: pending,
          declinedAt: declinedAt,
          pendingCount: pendingCount,
          recentArrivals: recent,
          now: now,
        );

    test('a short, first request is admitted', () {
      expect(admit(), RequestDecision.admit);
    });

    test('an intro longer than 140 characters is refused', () {
      expect(admit(text: 'x' * 141), RequestDecision.tooLong);
      expect(admit(text: 'x' * 140), RequestDecision.admit);
    });

    test('an empty intro is refused', () {
      expect(admit(text: '   '), RequestDecision.empty);
    });

    test('a second request from the same person while one is pending is ignored', () {
      expect(admit(pending: true), RequestDecision.duplicate);
    });

    test('a decline holds for 30 days, then a fresh request may come', () {
      expect(admit(declinedAt: now.subtract(const Duration(days: 29))),
          RequestDecision.declined);
      expect(admit(declinedAt: now.subtract(const Duration(days: 31))),
          RequestDecision.admit);
    });

    test('at most 20 pending requests', () {
      expect(admit(pendingCount: 19), RequestDecision.admit);
      expect(admit(pendingCount: 20), RequestDecision.full);
    });

    test('at most 5 new requests in any 10 minutes', () {
      final four = List.generate(4, (i) => now.subtract(Duration(minutes: i)));
      final five = List.generate(5, (i) => now.subtract(Duration(minutes: i)));
      final old = List.generate(9, (i) => now.subtract(Duration(minutes: 11 + i)));
      expect(admit(recent: four), RequestDecision.admit);
      expect(admit(recent: five), RequestDecision.tooMany);
      expect(admit(recent: old), RequestDecision.admit);
    });
  });

  group('sending a request', () {
    test('one per person per 24 hours', () {
      expect(
          canSendRequest(
              lastToThem: now.subtract(const Duration(hours: 23)),
              sentLastHour: 0,
              now: now),
          isFalse);
      expect(
          canSendRequest(
              lastToThem: now.subtract(const Duration(hours: 25)),
              sentLastHour: 0,
              now: now),
          isTrue);
    });

    test('at most 10 an hour in all', () {
      expect(canSendRequest(lastToThem: null, sentLastHour: 9, now: now), isTrue);
      expect(canSendRequest(lastToThem: null, sentLastHour: 10, now: now), isFalse);
    });
  });

  group('time limits', () {
    test('a request expires after 72 hours and never sooner', () {
      expect(isExpired(now.subtract(const Duration(hours: 71)), now), isFalse);
      expect(isExpired(now.subtract(const Duration(hours: 73)), now), isTrue);
    });

    test('Discoverable counts down from 60 minutes and stops at zero', () {
      expect(discoverableLeft(now.subtract(const Duration(minutes: 18)), now),
          const Duration(minutes: 42));
      expect(discoverableLeft(now.subtract(const Duration(minutes: 90)), now),
          Duration.zero);
    });
  });
}
