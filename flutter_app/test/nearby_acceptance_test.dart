import 'dart:async';

import 'package:flutter_app/services/mesh_blocks.dart';
import 'package:flutter_app/services/mesh_service.dart';
import 'package:flutter_app/services/nearby_rules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mesh_fakes.dart';

/// Acceptance-first, end to end on fake phones: the real service, crypto and
/// framing, with only the radio replaced.
///
/// Every new conversation starts as a request and opens only when the other
/// person accepts; Trusted refuses strangers; Invisible is found by nobody;
/// a decline does not reopen; broadcast reaches connections only; a blocked
/// phone learns nothing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Phone a, b, c;
  List<Phone> all() => [a, b, c];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    MeshBlocks.instance.resetForTest();
    a = Phone('Asha', 11);
    b = Phone('Ben', 12);
    c = Phone('Cy', 13);
  });

  Future<void> startAll(
      {NearbyMode a0 = NearbyMode.discoverable,
      NearbyMode b0 = NearbyMode.discoverable,
      NearbyMode c0 = NearbyMode.discoverable}) async {
    await a.start(mode: a0);
    await b.start(mode: b0);
    await c.start(mode: c0);
  }

  test('a request, accepted, opens the conversation on both phones', () async {
    await startAll();
    await link(a, b, all());

    // Not yet a connection: a message is refused, a request goes.
    expect(await a.svc.sendTo(b.node, 'hello?'), isFalse);
    expect(await a.svc.requestTo(b.node, 'Ben', 'Hi Ben, heading to the falls?'),
        RequestSend.sent);
    await settle(all());
    expect(b.contacts.incoming.value.single.text, 'Hi Ben, heading to the falls?');
    expect(b.svc.debugConversation(a.node), isNull,
        reason: 'a request is not a conversation until accepted');
    expect(b.contacts.isConnection(a.node), isFalse);

    await b.svc.acceptRequest(a.node);
    await settle(all());
    expect(b.contacts.isConnection(a.node), isTrue);
    expect(a.contacts.isConnection(b.node), isTrue,
        reason: 'the accept reached the requester');
    expect(b.textsWith(a), ['Hi Ben, heading to the falls?']);
    expect(a.textsWith(b), ['Hi Ben, heading to the falls?']);

    expect(await b.svc.sendTo(a.node, 'Yes! See you there'), isTrue);
    await settle(all());
    expect(a.textsWith(b).last, 'Yes! See you there');
  });

  test("a stranger's plain message (an older build) arrives as a request",
      () async {
    await startAll();
    // Ben's phone treats Asha as a connection; Asha has never accepted Ben.
    await b.contacts.connect(a.node, 'Asha');
    await link(a, b, all());
    await b.svc.sendTo(a.node, 'remember me?');
    await settle(all());
    expect(a.svc.debugConversation(b.node), isNull);
    expect(a.contacts.incoming.value.single.text, 'remember me?');
  });

  test('Trusted drops requests and messages from strangers', () async {
    await startAll(b0: NearbyMode.trusted);
    await link(a, b, all());
    await a.svc.requestTo(b.node, 'Ben', 'Hi');
    await settle(all());
    expect(b.contacts.incoming.value, isEmpty);
    expect(b.svc.debugConversation(a.node), isNull);
  });

  test('a Trusted phone shares no nickname, and strangers do not list it',
      () async {
    await startAll(b0: NearbyMode.trusted);
    await link(a, b, all());
    expect(a.svc.nearby.value.where((p) => p.nodeId == b.node), isEmpty,
        reason: 'an unnamed phone is someone keeping to their connections');
  });

  test('a Trusted phone is listed by its connections, under the saved name',
      () async {
    await startAll(b0: NearbyMode.trusted);
    await a.contacts.connect(b.node, 'Ben (from the hostel)');
    await b.contacts.connect(a.node, 'Asha');
    await link(a, b, all());
    final row = a.svc.nearby.value.singleWhere((p) => p.nodeId == b.node);
    expect(row.name, 'Ben (from the hostel)');
    expect(await a.svc.sendTo(b.node, 'hi'), isTrue);
    await settle(all());
    expect(b.textsWith(a), ['hi']);
  });

  test('Invisible links to nobody and answers nobody', () async {
    await startAll(a0: NearbyMode.invisible);
    // Asha's phone will not open a link...
    a.io.pair('c:Ben', b.svc, 'p:Asha');
    expect(await a.svc.debugLinkUp('Ben', name: 'Ben'), isNull);
    // ...and a link Ben opens to her is never answered.
    await link(b, a, all());
    expect(b.svc.nearby.value.where((p) => p.nodeId == a.node), isEmpty);
    expect(a.svc.debugLinkIds, isEmpty);
  });

  test('a decline is silent and the same person cannot ask again', () async {
    await startAll();
    await link(a, b, all());
    await a.svc.requestTo(b.node, 'Ben', 'Hi');
    await settle(all());
    await b.svc.declineRequest(a.node);
    expect(b.contacts.incoming.value, isEmpty);

    // Asha's phone knows nothing of the decline; clear its own limit and
    // ask again straight away -- Ben's phone still refuses it.
    a.contacts.outgoing.value = const {};
    expect(await a.svc.requestTo(b.node, 'Ben', 'Hi again'), RequestSend.sent);
    await settle(all());
    expect(b.contacts.incoming.value, isEmpty);
    expect(a.contacts.isConnection(b.node), isFalse);
  });

  test('one request per person per day from this phone', () async {
    await startAll();
    await link(a, b, all());
    expect(await a.svc.requestTo(b.node, 'Ben', 'Hi'), RequestSend.sent);
    expect(await a.svc.requestTo(b.node, 'Ben', 'Hi?'), RequestSend.tooSoon);
    expect(await a.svc.requestTo(b.node, 'Ben', 'x' * 141), RequestSend.tooLong);
  });

  test('an accept nobody asked for makes nobody a connection', () async {
    await startAll();
    await link(a, b, all());
    await b.svc.debugControl(a.node, {'k': 'acc', 'id': 'forged'});
    await settle(all());
    expect(a.contacts.isConnection(b.node), isFalse);
  });

  test('broadcast reaches connections in range, and nobody else', () async {
    await startAll();
    await a.contacts.connect(b.node, 'Ben');
    await b.contacts.connect(a.node, 'Asha');
    await link(a, b, all());
    await link(a, c, all()); // Cy is in range but a stranger
    final sent = await a.svc.broadcastToConnections('Meet at the bus stop at 6');
    await settle(all());
    expect(sent, 1);
    expect(b.textsWith(a), ['Meet at the bus stop at 6']);
    expect(c.svc.debugConversation(a.node), isNull);
    expect(c.contacts.incoming.value, isEmpty,
        reason: 'not even as a request');
  });

  test('a blocked phone gets no handshake and so learns nothing', () async {
    await startAll();
    await MeshBlocks.instance.block(b.node, 'Ben');
    await link(b, a, all()); // Ben opens a link to Asha
    expect(b.svc.nearby.value.where((p) => p.nodeId == a.node), isEmpty);
    expect(a.svc.debugLinkIds, isEmpty);
  });

  test('blocking forgets their request', () async {
    await startAll();
    await link(a, b, all());
    await a.svc.requestTo(b.node, 'Ben', 'Hi');
    await settle(all());
    await b.svc.blockPerson(a.node, 'Asha');
    expect(b.contacts.incoming.value, isEmpty);
  });

  /// Both phones forget the link between them, as when they walk apart.
  Future<void> apart(Phone x, Phone y) async {
    for (final p in [x, y]) {
      for (final id in p.svc.debugLinkIds.toList()) {
        p.svc.debugLinkDown(id);
      }
    }
    await settle(all());
  }

  test('an accept made out of range lands before the first reply', () async {
    await startAll();
    await link(a, b, all());
    await a.svc.requestTo(b.node, 'Ben', 'Hi Ben');
    await settle(all());
    await apart(a, b);

    // Ben accepts and replies while Asha is gone: both wait.
    await b.svc.acceptRequest(a.node);
    expect(await b.svc.sendTo(a.node, 'Hi Asha!'), isTrue);
    await settle(all());
    expect(b.contacts.owesAccept(a.node), isTrue);

    await link(a, b, all());
    expect(a.contacts.isConnection(b.node), isTrue);
    expect(b.contacts.owesAccept(a.node), isFalse);
    expect(a.textsWith(b), ['Hi Ben', 'Hi Asha!'],
        reason: 'the reply arrives in the chat, not as a stranger request');
    expect(a.contacts.incoming.value, isEmpty);
  });

  test('a mode chosen while the radio starts is the mode it ends in',
      () async {
    await startAll(a0: NearbyMode.trusted);
    final starts = a.io.radioStarts;
    a.io.startGate = Completer<void>();
    unawaited(a.contacts.setMode(NearbyMode.invisible)); // starts, held
    await settle([a]);
    await a.contacts.setMode(NearbyMode.trusted); // while it is held
    a.io.startGate!.complete();
    await settle([a]);
    expect(a.io.advertised, isTrue,
        reason: 'Trusted advertises; the Invisible start was caught up');
    expect(a.io.radioStarts, starts + 2);
    expect(a.svc.status.value, contains('connections only'));
  });

  test('blocking drops their link and does not relink to them', () async {
    await startAll();
    await link(a, b, all());
    await a.svc.blockPerson(b.node, 'Ben');
    await settle(all());
    expect(a.svc.debugLinkIds.where((id) => id == 'c:Ben'), isEmpty);
    expect(await a.svc.debugLinkUp('Ben', name: 'Ben'), isNull);
  });

  test('people already talking both ways carry over as connections',
      () async {
    final now = DateTime.now().toIso8601String();
    Future<void> say(String node, String id, bool mine) =>
        a.history.saveMeshMessage(
            peerNode: node,
            peerName: 'Old friend',
            msgId: id,
            text: 'hey',
            mine: mine,
            at: now);
    await say('aaaaaaaaaaaa', 'm1', true);
    await say('aaaaaaaaaaaa', 'm2', false);
    await say('cccccccccccc', 'm3', false); // only ever wrote to us
    await a.svc.loadThreads();
    expect(a.contacts.isConnection('aaaaaaaaaaaa'), isTrue);
    expect(a.contacts.isConnection('cccccccccccc'), isFalse);
  });

  test("a handshake claiming a connection's key cannot rename them", () async {
    await startAll();
    await a.contacts.connect(b.node, 'Ben (hostel)');
    await b.contacts.connect(a.node, 'Asha');
    await link(a, b, all()); // Ben's handshake carries the name "Ben"
    expect(a.contacts.connections.value[b.node]!.name, 'Ben (hostel)',
        reason: 'the name accepted under, not the one on the air');
    final row = a.svc.nearby.value.singleWhere((p) => p.nodeId == b.node);
    expect(row.name, 'Ben (hostel)');
  });

  test('text is cleaned before it is stored', () async {
    await startAll();
    await a.contacts.connect(b.node, 'Ben');
    await b.contacts.connect(a.node, 'Asha');
    await link(a, b, all());
    await a.svc.sendTo(b.node, 'invoice\u202Etxt.exe');
    await settle(all());
    expect(b.textsWith(a), ['invoicetxt.exe']);
  });
}
