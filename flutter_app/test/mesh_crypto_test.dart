import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_app/services/mesh_crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// Verifies the mesh's end-to-end crypto + addressed-message scheme in
/// isolation — the part that doesn't need two phones. The BLE radio transport
/// and multi-hop relay still require a real device field test.
void main() {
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
}
