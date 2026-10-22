import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_app/services/mesh_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Verifies the mesh's end-to-end crypto + addressed-message scheme in
/// isolation — the part that doesn't need two phones. The BLE radio transport
/// and multi-hop relay still require a real device field test.
void main() {
  // The persistent identity uses SharedPreferences; give it a mock.
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  final x = X25519();
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  // Mirrors MeshCrypto.sessionKey: ECDH(myPriv, theirPub) → HKDF.
  Future<SecretKey> sessionKey(SimpleKeyPair mine, SimplePublicKey theirs) async {
    final shared = await x.sharedSecretKey(keyPair: mine, remotePublicKey: theirs);
    return hkdf.deriveKey(
        secretKey: shared, nonce: const [], info: utf8.encode('goyo-nearby-chat'));
  }

  test('two nodes agree on a key; an E2E message round-trips; a third cannot read it',
      () async {
    final alice = await x.newKeyPair();
    final bob = await x.newKeyPair();
    final carol = await x.newKeyPair();
    final alicePub = await alice.extractPublicKey();
    final bobPub = await bob.extractPublicKey();

    // Both directions derive the SAME shared key (the handshake / addressing).
    final kA = await sessionKey(alice, bobPub);
    final kB = await sessionKey(bob, alicePub);
    expect(await kA.extractBytes(), await kB.extractBytes(),
        reason: 'X25519 ECDH must agree both ways');

    // Alice seals with MeshCrypto's real packing; Bob opens it.
    const msg = 'meet at the harbour — no signal out here';
    final blob = await MeshCrypto.seal(kA, msg);
    expect(await MeshCrypto.open(kB, blob), msg);

    // A relay / eavesdropper with the wrong key cannot decrypt it.
    final kC = await sessionKey(carol, alicePub);
    await expectLater(MeshCrypto.open(kC, blob), throwsA(anything));
  });

  test('node identity is stable within a run and derived from the public key',
      () async {
    final id1 = await MeshCrypto.nodeId();
    final id2 = await MeshCrypto.nodeId();
    expect(id1, id2, reason: 'node id must be stable within a session');
    expect(id1.length, 12, reason: '6 bytes as hex');
    expect((await MeshCrypto.publicKey()).length, 32,
        reason: 'X25519 public key length');
  });

  test('tampered ciphertext fails the MAC (authenticity)', () async {
    final a = await x.newKeyPair();
    final b = await x.newKeyPair();
    final key = await sessionKey(a, await b.extractPublicKey());
    final blob = await MeshCrypto.seal(key, 'authentic');
    blob[blob.length - 1] ^= 0xFF; // flip a byte of the ciphertext
    await expectLater(MeshCrypto.open(key, blob), throwsA(anything));
  });

  test('identities from seeds derive the production session key both ways',
      () async {
    // The mesh tests build several phones in one process from fixed seeds, so
    // the derivation they use must be the production one, not a copy of it.
    final a = await MeshCrypto.keyPairFromSeed(List<int>.filled(32, 1));
    final b = await MeshCrypto.keyPairFromSeed(List<int>.filled(32, 2));
    final aPub = (await a.extractPublicKey()).bytes;
    final bPub = (await b.extractPublicKey()).bytes;
    final kAB = await MeshCrypto.sessionKeyWith(a, bPub);
    final kBA = await MeshCrypto.sessionKeyWith(b, aPub);
    expect(await kAB.extractBytes(), await kBA.extractBytes());
    expect(await kAB.extractBytes(),
        await (await sessionKey(a, await b.extractPublicKey())).extractBytes(),
        reason: 'same ECDH + HKDF as the handshake has always used');
    expect(await MeshCrypto.nodeIdFor(aPub),
        isNot(await MeshCrypto.nodeIdFor(bPub)));
  });

  test('identity is persisted so the node id is stable across restarts',
      () async {
    final id = await MeshCrypto.nodeId();
    final prefs = await SharedPreferences.getInstance();
    // The 32-byte seed is saved → the same keypair + node id return next run.
    expect(prefs.getString('mesh_identity_seed'), isNotNull);
    expect(id, await MeshCrypto.nodeId());
  });
}
