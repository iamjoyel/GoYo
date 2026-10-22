import 'dart:convert';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter_app/services/mesh_blocks.dart';
import 'package:flutter_app/services/mesh_crypto.dart';
import 'package:flutter_app/services/mesh_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mesh_fakes.dart';

/// Offline Nearby end to end, on fake phones: the real service, crypto,
/// framing (16-byte fragments) and packet handling, with only the radio
/// replaced. These are the owner's reports 6 and 7 as tests — one person, one
/// conversation, and a mesh that comes back after Bluetooth goes off.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Phone a, b, c, d;
  List<Phone> all() => [a, b, c, d];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    MeshBlocks.instance.resetForTest();
    a = Phone('A', 1);
    b = Phone('B', 2);
    c = Phone('C', 3);
    d = Phone('D', 4);
    for (final p in all()) {
      await p.start();
    }
  });

  test('a link either way round and a reply all land in one conversation',
      () async {
    await link(a, b, all());
    await a.svc.sendTo(b.node, 'hi');
    await settle(all());
    await b.svc.sendTo(a.node, 'yo'); // over B's inbound link
    await settle(all());
    await link(b, a, all()); // now a link each way
    await b.svc.sendTo(a.node, 'again'); // over B's own outbound link
    await settle(all());

    expect(a.textsWith(b), ['hi', 'yo', 'again']);
    expect(b.textsWith(a), ['hi', 'yo', 'again']);
    expect(a.svc.nearby.value.where((p) => p.nodeId == b.node), hasLength(1),
        reason: 'two links, one person');
    expect(a.svc.nearby.value, hasLength(1));
  });

  test('a message sent before any link waits, then goes and is saved sent',
      () async {
    await a.svc.sendTo(b.node, 'early');
    await settle(all());
    final waiting = a.svc.debugConversation(b.node)!.messages.value.single;
    expect(waiting.pending, isTrue);
    expect(a.history.rows.single['pending'], 1,
        reason: 'saved straight away, so a restart keeps it');

    await link(a, b, all());
    expect(b.textsWith(a), ['early']);
    expect(a.svc.debugConversation(b.node)!.pending, isEmpty);
    expect(a.history.rows.single['pending'], 0);
  });

  test('a failed direct write drops the link and the message routes round',
      () async {
    await link(a, b, all());
    await link(a, c, all());
    await link(c, b, all());
    a.io.broken.add('c:B'); // B walked off on that link
    await a.svc.sendTo(b.node, 'via C');
    await settle(all());
    expect(a.svc.debugLinkIds, isNot(contains('c:B')));
    expect(a.svc.debugConversation(b.node)!.pending.map((m) => m.text),
        ['via C'],
        reason: 'not heard through anyone yet, so it waits');

    await b.svc.debugAnnounce(); // reaches A through C, one hop
    await settle(all());
    expect(b.textsWith(a), ['via C']);
    expect(a.svc.debugConversation(b.node)!.pending, isEmpty);
  });

  test('a message to someone out of reach waits, rather than flood to strangers',
      () async {
    await link(a, b, all());
    await link(a, c, all());
    a.io.broken.add('c:B');
    final framesBefore = a.io.frames;
    await a.svc.sendTo(b.node, 'later');
    await settle(all());
    // Only the failed attempt on the dead link; nothing flooded to C.
    expect(a.io.frames, framesBefore);
    expect(a.svc.debugConversation(b.node)!.pending.map((m) => m.text),
        ['later']);
    expect(c.svc.log.value.where((l) => l.contains(b.node)), isEmpty);
  });

  test('a link opened to us that skipped its handshake is closed', () async {
    await link(a, b, all());
    // B restarts its app while A stays connected: B forgets the link, and
    // A's next message arrives on what B sees as a brand-new connection.
    await b.svc.disable();
    await b.svc.debugStart('B');
    await a.svc.sendTo(b.node, 'after restart');
    await settle(all());
    expect(b.svc.debugLinkIds, isEmpty, reason: 'closed, so A reconnects');
    expect(a.svc.debugLinkIds, isNot(contains('c:B')),
        reason: 'A saw the close and dropped its side');
  });

  test('a routed packet delivered twice is shown and stored once', () async {
    await link(a, b, all());
    final key = await a.keys.sessionKey(await b.keys.publicKey());
    final packet = {
      'id': 'deadbeef00000001',
      'ttl': 5,
      'from': a.node,
      'to': b.node,
      'blob': base64Encode(await MeshCrypto.seal(key, 'once')),
    };
    await b.svc.debugFlood(MeshService.debugAddressedType, {...packet}, 'p:A');
    // Switching off and on keeps the seen ids, so a packet still circulating
    // is not taken for a new one.
    await b.svc.disable();
    await b.svc.debugStart('B');
    await b.svc.debugFlood(MeshService.debugAddressedType, {...packet}, 'p:A');
    await settle(all());

    expect(b.textsWith(a), ['once']);
    expect(b.history.rows.where((r) => r['text'] == 'once'), hasLength(1));
  });

  test('Bluetooth off suspends truthfully; on resumes; nothing is lost',
      () async {
    await link(a, b, all());
    await a.svc.sendTo(b.node, 'before');
    await a.svc.broadcast('to all');
    await settle(all());
    final chat = a.svc.debugConversation(b.node)!;

    // A blip that recovers before the debounce does nothing.
    a.svc.suspendDebounce = const Duration(milliseconds: 50);
    a.svc.debugAdapter(
        BluetoothLowEnergyState.poweredOn, BluetoothLowEnergyState.poweredOff);
    a.svc.debugAdapter(
        BluetoothLowEnergyState.poweredOn, BluetoothLowEnergyState.poweredOn);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(a.svc.active.value, isTrue);
    expect(a.svc.debugLinkIds, contains('c:B'));

    a.svc.suspendDebounce = Duration.zero;
    a.svc.debugAdapter(
        BluetoothLowEnergyState.poweredOff, BluetoothLowEnergyState.poweredOn);
    await settle(all());
    expect(a.svc.active.value, isFalse);
    expect(a.svc.enabled.value, isTrue, reason: 'the switch is still on');
    expect(a.svc.status.value, contains('Bluetooth is off'));
    expect(a.svc.debugLinkIds, isEmpty);
    expect(a.svc.nearby.value, isEmpty);
    expect(chat.reach.value, MeshReach.away);

    await a.svc.sendTo(b.node, 'while off');
    expect(chat.pending.map((m) => m.text), ['while off']);

    a.svc.debugAdapter(
        BluetoothLowEnergyState.poweredOn, BluetoothLowEnergyState.poweredOn);
    await settle(all());
    expect(a.svc.active.value, isTrue);
    expect(a.io.radioStarts, 1, reason: 'service, advertising and scan again');

    await link(a, b, all()); // they find each other again
    expect(identical(a.svc.debugConversation(b.node), chat), isTrue);
    expect(b.textsWith(a), ['before', 'while off']);
    expect(a.svc.broadcasts.value.map((m) => m.text), ['to all']);
  });

  test('switching Nearby off and on keeps the conversation and the feed',
      () async {
    await link(a, b, all());
    await b.svc.broadcast('hello all');
    await a.svc.sendTo(b.node, 'one');
    await settle(all());
    final chat = a.svc.debugConversation(b.node)!;

    await a.svc.disable();
    expect(a.svc.status.value, 'Off');
    await a.svc.debugStart('A');

    expect(identical(a.svc.conversationFor(b.node), chat), isTrue,
        reason: 'an open chat screen holds this object');
    expect(a.svc.broadcasts.value.map((m) => m.text), ['hello all']);
    await link(a, b, all());
    await a.svc.sendTo(b.node, 'two');
    await settle(all());
    expect(b.textsWith(a), ['one', 'two']);
  });

  test('a forged announce is ignored and not relayed; a real one is', () async {
    await link(a, b, all());
    await link(a, d, all());
    final mallory = await c.keys.publicKey();
    final framesBefore = a.io.frames;
    await a.svc.debugFlood(
        MeshService.debugAnnounceType,
        {
          'id': 'f00d000000000001',
          'ttl': 4,
          'node': b.node, // claims to be B…
          'name': 'Mallory',
          'seq': 999,
          'pub': base64Encode(mallory), // …with C's key
        },
        'c:B');
    await settle(all());
    expect(a.io.frames, framesBefore, reason: 'not relayed to D');
    expect(a.svc.nearby.value.map((p) => p.name), isNot(contains('Mallory')));

    await a.svc.debugFlood(
        MeshService.debugAnnounceType,
        {
          'id': 'f00d000000000002',
          'ttl': 4,
          'node': c.node,
          'name': 'C',
          'seq': 1,
          'pub': base64Encode(mallory),
        },
        'c:B');
    await settle(all());
    expect(a.io.frames, greaterThan(framesBefore), reason: 'relayed to D');
    final relayed = a.svc.nearby.value.where((p) => p.nodeId == c.node);
    expect(relayed.single.reach, MeshReach.relayed);
  });

  test('blocking someone keeps relay links but hides and drops them', () async {
    await link(a, b, all());
    await b.svc.sendTo(a.node, 'before block');
    await settle(all());
    await a.svc.blockPerson(b.node, 'B');

    expect(a.svc.debugLinkIds, contains('c:B'),
        reason: 'this phone still relays for everyone else');
    expect(a.svc.nearby.value, isEmpty);
    expect(a.svc.debugConversation(b.node), isNull);

    await b.svc.sendTo(a.node, 'after block');
    await settle(all());
    expect(a.svc.debugConversation(b.node), isNull,
        reason: 'dropped unread, no conversation reappears');
  });

  test('no log line holds message text', () async {
    await link(a, b, all());
    await a.svc.sendTo(b.node, 'secret-direct-7731');
    await a.svc.broadcast('secret-broadcast-7731');
    await settle(all());
    for (final p in [a, b]) {
      expect(p.svc.log.value.where((l) => l.contains('7731')), isEmpty);
    }
  });
}
