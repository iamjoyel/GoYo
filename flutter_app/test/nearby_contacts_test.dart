import 'dart:convert';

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
    expect(store.acceptsToSend, {'aa': 'r1'},
        reason: 'the accept names the request it answers');
    expect(store.owesAccept('aa'), isTrue);
    await restart();
    expect(store.isConnection('aa'), isTrue);
    expect(store.acceptsToSend, {'aa': 'r1'});
    await store.acceptSent('aa');
    expect(store.owesAccept('aa'), isFalse);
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

  test('an accept counts only for the request this phone actually sent',
      () async {
    expect(await store.onAccepted('dd', 'Dee', requestId: 'q1', now: now),
        isNull);
    expect(store.isConnection('dd'), isFalse);
    await store.markRequested('dd', 'Dee', 'Hello', id: 'q1', now: now);
    expect(await store.onAccepted('dd', 'Dee', requestId: 'other', now: now),
        isNull,
        reason: 'an accept naming some other request');
    expect(await store.onAccepted('dd', 'Dee', requestId: '', now: now),
        isNull);
    expect(await store.onAccepted('dd', 'Dee', requestId: 'q1', now: now),
        isNotNull);
    expect(store.isConnection('dd'), isTrue);
  });

  test('an accept made in time still counts when it arrives late', () async {
    // They accepted at 48 h, out of range; the phones met again at 80 h.
    // They have treated us as a connection since, so this phone must too.
    await store.markRequested('ee', 'Eve', 'Hello', id: 'q1', now: now);
    expect(
        await store.onAccepted('ee', 'Eve',
            requestId: 'q1', now: now.add(const Duration(hours: 80))),
        isNotNull);
    expect(store.isConnection('ee'), isTrue);
  });

  test('a stale accept, after the decline hold, does not connect', () async {
    await store.markRequested('ef', 'Efa', 'Hello', id: 'q1', now: now);
    expect(
        await store.onAccepted('ef', 'Efa',
            requestId: 'q1', now: now.add(const Duration(days: 31))),
        isNull);
    expect(store.isConnection('ef'), isFalse);
  });

  test('a request longer than an intro is kept, cut short', () async {
    final d = await store.addRequest(
        node: 'lg', name: 'Lee', text: 'x' * 300, id: 'r1', now: now);
    expect(d, RequestDecision.admit);
    expect(store.incoming.value.single.text.runes.length, requestMaxChars);
  });

  test('names are cleaned before they are kept', () async {
    await store.addRequest(
        node: 'nm', name: '  Asha\nfrom   Kochi ', text: 'Hi', id: 'r1', now: now);
    expect(store.incoming.value.single.name, 'Asha from Kochi');
  });

  test('the hourly cap counts accepted requests too', () async {
    for (var i = 0; i < maxRequestsSentPerHour; i++) {
      await store.markRequested('h$i', 'P$i', 'Hi', id: 'q$i', now: now);
      await store.onAccepted('h$i', 'P$i', requestId: 'q$i', now: now);
    }
    expect(store.outgoing.value, isEmpty);
    expect(store.canRequest('zz', now), isFalse);
  });

  test('a bad saved row is skipped, and the rest is kept', () async {
    await store.addRequest(
        node: 'bb', name: 'Ben', text: 'Hey', id: 'r1', now: now);
    await store.decline('bb', now: now);
    await store.connect('cc', 'Cy', now: now);
    final prefs = await SharedPreferences.getInstance();
    final key = prefs.getKeys().firstWhere((k) => k.contains('contacts'));
    final j = jsonDecode(prefs.getString(key)!) as Map<String, dynamic>;
    j['incoming'] = [
      {'name': 'no node'},
    ];
    await prefs.setString(key, jsonEncode(j));
    await restart();
    expect(store.isConnection('cc'), isTrue);
    expect(store.incoming.value, isEmpty);
    final again = await store.addRequest(
        node: 'bb', name: 'Ben', text: 'Hey', id: 'r2', now: now);
    expect(again, RequestDecision.declined,
        reason: 'the decline survived the bad row');
  });

  test('one request per person per day, and none to a connection', () async {
    expect(store.canRequest('ff', now), isTrue);
    await store.markRequested('ff', 'Fay', 'Hi', id: 'q1', now: now);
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

  test('blocking forgets an accept still owed to them', () async {
    await store.addRequest(
        node: 'ow', name: 'Ola', text: 'Hi', id: 'r1', now: now);
    await store.accept('ow', now: now);
    await store.forgetRequests('ow');
    expect(store.owesAccept('ow'), isFalse);
  });

  test('blocking forgets their requests but keeps the connection record', () async {
    await store.addRequest(
        node: 'jj', name: 'Jo', text: 'Hi', id: 'r1', now: now);
    await store.markRequested('jj', 'Jo', 'Hi', id: 'q1', now: now);
    await store.forgetRequests('jj');
    expect(store.incoming.value, isEmpty);
    expect(store.outgoing.value, isEmpty);
  });
}
