import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// End-to-end encryption for offline nearby chat. The device keeps a PERSISTENT
/// X25519 identity (a 32-byte seed saved on-device) so its node id is stable
/// across app runs — which is what lets durable message history reconnect a
/// conversation with the same person. A handshake exchanges public keys, both
/// sides derive the same shared key (HKDF-SHA256), and messages are sealed with
/// ChaCha20-Poly1305.
class MeshCrypto {
  static final _x = X25519();
  static final _cipher = Chacha20.poly1305Aead();
  static SimpleKeyPair? _pair;

  static Future<SimpleKeyPair> _keyPair() async {
    if (_pair != null) return _pair!;
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('mesh_identity_seed');
    final List<int> seed;
    if (saved != null) {
      seed = base64Decode(saved);
    } else {
      final r = Random.secure();
      seed = List<int>.generate(32, (_) => r.nextInt(256));
      await prefs.setString('mesh_identity_seed', base64Encode(seed));
    }
    return _pair = await keyPairFromSeed(seed);
  }

  /// The identity a 32-byte [seed] produces. Public so the mesh tests can stand
  /// up several phones in one process with the production derivation.
  static Future<SimpleKeyPair> keyPairFromSeed(List<int> seed) =>
      _x.newKeyPairFromSeed(seed);

  /// Our public key bytes, sent in the handshake / identity announce.
  static Future<Uint8List> publicKey() async {
    final pk = await (await _keyPair()).extractPublicKey();
    return Uint8List.fromList(pk.bytes);
  }

  /// A short node id derived from a public key — stable across runs (identity
  /// is persistent). Used to address routed messages and to key chat history.
  static Future<String> nodeIdFor(List<int> publicKeyBytes) async {
    final digest = await Sha256().hash(publicKeyBytes);
    return digest.bytes
        .take(6)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static String? _nodeId;
  static Future<String> nodeId() async =>
      _nodeId ??= await nodeIdFor(await publicKey());

  /// Derive the shared session key from the peer's public key.
  static Future<SecretKey> sessionKey(Uint8List peerPublicKey) async =>
      sessionKeyWith(await _keyPair(), peerPublicKey);

  /// [sessionKey] for an explicit identity — the one derivation both the app
  /// and the multi-phone tests use.
  static Future<SecretKey> sessionKeyWith(
      SimpleKeyPair mine, List<int> peerPublicKey) async {
    final shared = await _x.sharedSecretKey(
      keyPair: mine,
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
