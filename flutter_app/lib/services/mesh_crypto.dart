import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// End-to-end encryption for offline nearby chat. Each device makes an ephemeral
/// X25519 key pair per app run; a handshake exchanges public keys, both sides
/// derive the same shared key (HKDF-SHA256), and messages are sealed with
/// ChaCha20-Poly1305. Ephemeral keys mean a captured session can't be decrypted
/// later even if the phone is compromised.
class MeshCrypto {
  static final _x = X25519();
  static final _cipher = Chacha20.poly1305Aead();
  static SimpleKeyPair? _pair;

  static Future<SimpleKeyPair> _keyPair() async =>
      _pair ??= await _x.newKeyPair();

  /// Our public key bytes, sent in the handshake / identity announce.
  static Future<Uint8List> publicKey() async {
    final pk = await (await _keyPair()).extractPublicKey();
    return Uint8List.fromList(pk.bytes);
  }

  /// A short stable-per-run node id derived from our public key. Used to
  /// address routed (multi-hop) messages to a specific person.
  static String? _nodeId;
  static Future<String> nodeId() async {
    if (_nodeId != null) return _nodeId!;
    final digest = await Sha256().hash(await publicKey());
    return _nodeId = digest.bytes
        .take(6)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  /// Derive the shared session key from the peer's public key.
  static Future<SecretKey> sessionKey(Uint8List peerPublicKey) async {
    final shared = await _x.sharedSecretKey(
      keyPair: await _keyPair(),
      remotePublicKey:
          SimplePublicKey(peerPublicKey, type: KeyPairType.x25519),
    );
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    return hkdf.deriveKey(
      secretKey: shared,
      nonce: const [],
      info: utf8.encode('goyo-nearby-chat'),
    );
  }

  /// Seal text into a self-contained blob: [nonceLen][nonce][macLen][mac][cipher].
  static Future<Uint8List> seal(SecretKey key, String text) async {
    final box = await _cipher.encrypt(utf8.encode(text), secretKey: key);
    final nonce = box.nonce;
    final mac = box.mac.bytes;
    final out = BytesBuilder()
      ..addByte(nonce.length)
      ..add(nonce)
      ..addByte(mac.length)
      ..add(mac)
      ..add(box.cipherText);
    return out.toBytes();
  }

  /// Open a sealed blob back into text (throws if the MAC fails).
  static Future<String> open(SecretKey key, Uint8List blob) async {
    var i = 0;
    final nLen = blob[i++];
    final nonce = blob.sublist(i, i + nLen);
    i += nLen;
    final mLen = blob[i++];
    final mac = blob.sublist(i, i + mLen);
    i += mLen;
    final cipher = blob.sublist(i);
    final clear = await _cipher.decrypt(
      SecretBox(cipher, nonce: nonce, mac: Mac(mac)),
      secretKey: key,
    );
    return utf8.decode(clear);
  }
}
