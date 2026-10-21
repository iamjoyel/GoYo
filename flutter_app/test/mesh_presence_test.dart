import 'package:flutter_app/services/mesh_conversations.dart';
import 'package:flutter_test/flutter_test.dart';

/// "Nearby now" lists each person once, keyed by their node id, however many
/// Bluetooth links, announces and scan results describe them. The old page
/// listed the same phone in up to four places.
bool _none(String _) => false;

void main() {
  final now = DateTime(2026, 10, 21, 12);

  List<NearbyPerson> run({
    List<LinkSnapshot> links = const [],
    Map<String, HeardPerson> heard = const {},
    List<NearbyPeer> scanned = const [],
    bool Function(String) isBlocked = _none,
  }) =>
      nearbyNow(
        links: links,
        heard: heard,
        scanned: scanned,
        myNode: 'me0000000000',
        isBlocked: isBlocked,
        now: now,
      );

  test('both links and an announce for one person give one direct row', () {
    final people = run(
      links: const [
        LinkSnapshot('c:scanB', 'bbbbbbbbbbbb', 'Asha', true),
        LinkSnapshot('p:centralB', 'bbbbbbbbbbbb', 'Asha', true),
      ],
      heard: {'bbbbbbbbbbbb': HeardPerson('Asha', now, 0)},
      scanned: [NearbyPeer('scanB', 'Asha', -55, now)],
    );
    expect(people, hasLength(1));
    expect(people.single.nodeId, 'bbbbbbbbbbbb');
    expect(people.single.reach, MeshReach.direct);
    expect(people.single.rssi, -55, reason: 'the scan maps through the c: link');
  });

  test('a link that has not finished its handshake is not a person', () {
    final people = run(links: const [LinkSnapshot('p:x', null, 'Nearby traveller', false)]);
    expect(people, isEmpty);
  });

  test('a phone seen but not yet identified is listed until it is', () {
    final people = run(scanned: [NearbyPeer('scanC', 'Tom', -70, now)]);
    expect(people.single.nodeId, isNull);
    expect(people.single.scanId, 'scanC');
    expect(people.single.name, 'Tom');
  });

  test('an unidentified scan with a directly linked namesake is hidden', () {
    // Asha connected to us (p: link); her peripheral shows up in our scan
    // under a different id. Same name, same phone in practice.
    final people = run(
      links: const [LinkSnapshot('p:centralB', 'bbbbbbbbbbbb', 'Asha', true)],
      scanned: [NearbyPeer('scanB', 'asha', -60, now)],
    );
    expect(people, hasLength(1));
    expect(people.single.nodeId, 'bbbbbbbbbbbb');
  });

  test('someone heard through another phone is relayed, until they go quiet', () {
    final recent = run(heard: {'cccccccccccc': HeardPerson('Priya', now, 2)});
    expect(recent.single.reach, MeshReach.relayed);
    final stale = run(heard: {
      'cccccccccccc': HeardPerson('Priya', now.subtract(const Duration(seconds: 101)), 2),
    });
    expect(stale, isEmpty);
  });

  test('an adjacent announce without a live link means they left', () {
    final people = run(heard: {'bbbbbbbbbbbb': HeardPerson('Asha', now, 0)});
    expect(people, isEmpty);
  });

  test('me and blocked people are never listed', () {
    final people = run(
      links: const [
        LinkSnapshot('c:a', 'me0000000000', 'Me', true),
        LinkSnapshot('c:b', 'bbbbbbbbbbbb', 'Asha', true),
      ],
      heard: {'cccccccccccc': HeardPerson('Priya', now, 1)},
      isBlocked: (n) => n == 'bbbbbbbbbbbb' || n == 'cccccccccccc',
    );
    expect(people, isEmpty);
  });

  test('order: people in direct range first, then unidentified, then relayed', () {
    final people = run(
      links: const [LinkSnapshot('c:b', 'bbbbbbbbbbbb', 'Asha', true)],
      heard: {'cccccccccccc': HeardPerson('Priya', now, 1)},
      scanned: [NearbyPeer('scanT', 'Tom', -50, now)],
    );
    expect(people.map((p) => p.name), ['Asha', 'Tom', 'Priya']);
  });
}
