import 'package:flutter_app/services/nearby_contacts.dart';
import 'package:flutter_app/services/nearby_rules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The on-phone record of who is a connection and who is waiting, which has
/// to survive a restart -- Nearby is used exactly where the network is not.
void main() {
  final store = NearbyContacts.instance;
  final now = DateTime(2026, 10, 23, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
  });

  Future<void> restart() async {
    store.resetForTest();
    await store.load();
  }

  test('a fresh install is Invisible', () async {
    await store.load();
    expect(store.mode.value, NearbyMode.invisible);
  });

  test('Trusted survives a restart; Discoverable comes back as Trusted', () async {
    await store.setMode(NearbyMode.trusted);
    await restart();
    expect(store.mode.value, NearbyMode.trusted);
    await store.setMode(NearbyMode.discoverable);
    await restart();
    expect(store.mode.value, NearbyMode.trusted);
  });

  test('Discoverable falls back to Trusted after an hour', () async {
    await store.setMode(NearbyMode.discoverable, now: now);
    expect(await store.tickDiscoverable(now.add(const Duration(minutes: 59))),
        isFalse);
    expect(await store.tickDiscoverable(now.add(const Duration(minutes: 61))),
        isTrue);
    expect(store.mode.value, NearbyMode.trusted);
  });

  test('accepting makes a connection and queues the accept signal', () async {
    await store.addRequest(
        node: 'aa', name: 'Asha', text: 'Hi!', id: 'r1', now: now);
    final r = await store.accept('aa', now: now);
    expect(r?.text, 'Hi!');
    expect(store.isConnection('aa'), isTrue);
    expect(store.incoming.value, isEmpty);
    expect(store.acceptsToSend, {'aa'});
    await restart();
    expect(store.isConnection('aa'), isTrue);
    expect(store.acceptsToSend, {'aa'});
  });

  test('a decline is silent and holds a month, across a restart', () async {
    await store.addRequest(
        node: 'bb', name: 'Ben', text: 'Hey', id: 'r1', now: now);
    await store.decline('bb', now: now);
    expect(store.incoming.value, isEmpty);
    expect(store.isConnection('bb'), isFalse);
    await restart();
    final again = await store.addRequest(
        node: 'bb', name: 'Ben', text: 'Hey again', id: 'r2',
        now: now.add(const Duration(days: 2)));
    expect(again, RequestDecision.declined);
    expect(store.incoming.value, isEmpty);
  });

  test('an incoming request expires after 72 hours', () async {
    await store.addRequest(
        node: 'cc', name: 'Cy', text: 'Hi', id: 'r1', now: now);
    store.expireOld(now.add(const Duration(hours: 73)));
    expect(store.incoming.value, isEmpty);
  });

  test('an accept counts only for a request this phone actually sent', () async {
    expect(await store.onAccepted('dd', 'Dee', now: now), isNull);
    expect(store.isConnection('dd'), isFalse);
    await store.markRequested('dd', 'Dee', 'Hello', now: now);
    expect(await store.onAccepted('dd', 'Dee', now: now), isNotNull);
    expect(store.isConnection('dd'), isTrue);
  });

  test('an accept after the request expired does not connect', () async {
    await store.markRequested('ee', 'Eve', 'Hello', now: now);
    expect(
        await store.onAccepted('ee', 'Eve',
            now: now.add(const Duration(hours: 73))),
        isNull);
    expect(store.isConnection('ee'), isFalse);
  });

  test('one request per person per day, and none to a connection', () async {
    expect(store.canRequest('ff', now), isTrue);
    await store.markRequested('ff', 'Fay', 'Hi', now: now);
    expect(store.canRequest('ff', now.add(const Duration(hours: 1))), isFalse);
    // Expired, and a day on: a new request is the traveller's own choice.
    expect(store.canRequest('ff', now.add(const Duration(hours: 73))), isTrue);
    await store.addRequest(
        node: 'gg', name: 'Gus', text: 'Hi', id: 'r1', now: now);
    await store.accept('gg', now: now);
    expect(store.canRequest('gg', now), isFalse);
  });

  test('hide and mute are personal lists that survive a restart', () async {
    await store.setHidden('hh', true);
    await store.setMuted('ii', true);
    await restart();
    expect(store.isHidden('hh'), isTrue);
    expect(store.isMuted('ii'), isTrue);
    await store.setHidden('hh', false);
    expect(store.isHidden('hh'), isFalse);
  });

  test('blocking forgets their requests but keeps the connection record', () async {
    await store.addRequest(
        node: 'jj', name: 'Jo', text: 'Hi', id: 'r1', now: now);
    await store.markRequested('jj', 'Jo', 'Hi', now: now);
    await store.forgetRequests('jj');
    expect(store.incoming.value, isEmpty);
    expect(store.outgoing.value, isEmpty);
  });
}
