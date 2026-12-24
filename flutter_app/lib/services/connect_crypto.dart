import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

import '../api_config.dart';
import '../groups/group_api.dart';
import '../widgets/biometric_auth_sheet.dart';
import 'auth_service.dart';
import 'secure_http.dart' as http;

/// Encryption for Connect chats.
///
/// The shape of it
/// ---------------
/// Every traveller has one **master key**, made server-side the first time
/// they sign in. Every conversation has one **chat key**, shared by both
/// participants and stored wrapped under each of their master keys. Messages
/// and voice notes are sealed with the chat key using ChaCha20-Poly1305.
///
/// Signing back in with the same Google account fetches the master key, which
/// unwraps every chat key, which opens every past conversation. That is the
/// whole reason this design was chosen: the previous one kept the private key
/// on the device only, so reinstalling — or one keystore failure — lost the
/// entire history with no way back.
///
/// What this is and is not
/// -----------------------
/// The server can hand back the master key on the strength of a sign-in, with
/// nothing memorised by the user. It follows that **the server can decrypt
/// messages**. This is recoverable encryption, not end-to-end encryption, and
/// nothing in the app should tell a traveller otherwise.
///
/// What it does protect:
///
///  * A stolen database. Keys are wrapped with a secret held in the server's
///    environment, not in a table, so a Postgres dump is ciphertext.
///  * Other travellers. A chat key is only issued to a participant.
///  * Anything on the wire, and anything at rest on the phone — the keys sit
///    in the platform keystore.
///
/// What it does not: GoYo itself, or anyone holding both the database and the
/// server's environment.
class ConnectCrypto {
  ConnectCrypto._();

  static final _cipher = Chacha20.poly1305Aead();

  /// Keystore-backed (Android EncryptedSharedPreferences / iOS Keychain).
  ///
  /// This is now a cache rather than the only copy: everything here can be
  /// fetched again from the server after a sign-in, which is what makes losing
  /// it survivable instead of fatal.
  ///
  /// Swappable for tests, which need a keystore whose reads fail: the mock
  /// storage cannot throw, and a failed read is the one case where writing
  /// a default would destroy a real choice the read never saw.
  @visibleForTesting
  static FlutterSecureStorage store = const FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );
  static FlutterSecureStorage get _store => store;

  static String? _account;
  static Uint8List? _master;
  static final Map<int, Uint8List> _chatKeys = {};

  /// {a group's ref: its keys}, the fetches on their way, and whether what the
  /// keystore holds has been read into the first.
  static final Map<String, _GroupKeys> _groupKeys = {};
  static final Map<String, Future<_GroupKeys>> _groupFetches = {};
  static bool _groupKeysRead = false;

  /// Goes up whenever the keys are dropped. A fetch that began before must not
  /// bring one back.
  static int _dropped = 0;

  static String get _masterCacheKey => 'goyo_master_key_${_account ?? ""}';
  static String _chatCacheKey(int matchId) =>
      'goyo_chat_key_${_account ?? ""}_$matchId';

  /// One entry for all of them, so that signing out finds those too that were
  /// not opened since the last lock.
  static String get _groupCacheKey => 'goyo_group_keys_${_account ?? ""}';

  // ── Biometric gate ────────────────────────────────────────────────────────

  /// How long one answered challenge is good for: a day, from the moment it
  /// was answered.
  ///
  /// Fixed, not sliding. The old hour slid forward on every use, so anyone
  /// who opened Connect once an hour was never asked again and the grace had
  /// no end -- and an hour that never expires is a worse promise than a day
  /// that does, because nobody can predict the first one.
  ///
  /// Persisted, because a grace period that forgets itself when the app
  /// closes is not a day, it is a session. [_unlockedAtKey] holds the
  /// timestamp; it is per-account and cleared on sign-out.
  static const _unlockWindow = Duration(hours: 24);
  static DateTime? _unlockedAt;

  /// Whether the challenge is raised at all.
  ///
  /// A real choice, not a hidden one: someone who already unlocks their phone
  /// with a fingerprint may reasonably not want a second one in front of
  /// their messages, and making them answer it anyway just teaches them to
  /// dismiss prompts. Off means [isUnlocked] is always true -- the messages
  /// stay encrypted at rest either way, this only governs the challenge.
  static bool _gateEnabled = true;
  static bool get gateEnabled => _gateEnabled;

  /// Whether this account has an answer for the gate at all.
  ///
  /// The gate used to be two-state, with a missing key read as ON -- so every
  /// new account started locked, and opening Connect asked for a fingerprint
  /// from people who had not made a traveller card yet and had nothing to
  /// protect. Missing is now its own state. Undecided is still LOCKED in
  /// memory, because that is the safe answer for a lock while nothing is
  /// known, but it never prompts: `_challengeForConnect` in main returns
  /// early, and [settleGateDefault] decides it on the first profile lookup.
  static bool _gateDecided = false;
  static bool get gateDecided => _gateDecided;

  /// The last read of the choice threw rather than finding nothing.
  ///
  /// Kept apart from "missing" because the answer differs: a keystore that
  /// cannot be read may still HOLD a real choice, and writing a default over
  /// it would silently undo what someone set.
  static bool _gateReadFailed = false;

  /// Bumped whenever the gate opens or closes.
  ///
  /// Screens hold decrypted content, so they have to hear about the boundary
  /// rather than find out on their next fetch. Without it, answering the
  /// challenge left every chat preview still reading "Locked" until a
  /// pull-to-refresh nobody would think to try, and switching the lock back
  /// ON left the decrypted list sitting on screen -- a switch whose first act
  /// is to change nothing visible.
  static final ValueNotifier<int> lockState = ValueNotifier<int>(0);

  /// Announce a change, but never inside the caller's stack.
  ///
  /// [isUnlocked] is read during `build` (an intro row asks it), and it calls
  /// [lock] when the day runs out -- so notifying synchronously would be a
  /// setState in the middle of a build. The microtask lands after the frame's
  /// build phase instead.
  static void _announce() =>
      scheduleMicrotask(() => lockState.value = lockState.value + 1);

  static String get _gateKey => 'goyo_connect_gate_${_account ?? ""}';
  static String get _unlockedAtKey => 'goyo_unlocked_at_${_account ?? ""}';

  /// Turn the challenge on or off for this account.
  ///
  /// Returns false if the choice could not be written down. It used to
  /// swallow that in a bare `catch`, so a failed keystore write reported
  /// success and the setting silently reverted on the next launch -- for a
  /// security control, "I saved that" has to be true or said so.
  static Future<bool> setGateEnabled(bool on) async {
    final previous = _gateEnabled;
    _gateEnabled = on;
    try {
      await _store.write(key: _gateKey, value: on ? '1' : '0');
      _gateDecided = true;
      // Turning it back ON must not inherit a grace period earned before it
      // was switched off, or the first thing the new setting does is nothing.
      if (on) {
        _unlockedAt = null;
        await _store.delete(key: _unlockedAtKey);
      }
      _announce();
      return true;
    } catch (_) {
      _gateEnabled = previous;
      return false;
    }
  }

  /// Challenge the device holder RIGHT NOW, whatever the gate's state.
  ///
  /// [unlock] cannot be used to guard a change to the gate itself: it returns
  /// true without asking when the gate is off, and again when the day's grace
  /// is still good. Guarding the "Lock my messages" switch with it would be a
  /// no-op in exactly the case that matters -- someone holding an already
  /// unlocked phone, reaching for the switch that turns the lock off.
  ///
  /// Does not start or extend the grace period. This proves who is holding
  /// the phone; it does not open the messages.
  static Future<bool> challenge({required String reason}) async {
    // Nothing to challenge with. The gate was never enforceable on this
    // device, so refusing here would only trap someone in a setting they
    // could not change -- same reasoning as `unlock`.
    if (!await BiometricAvailability.isAvailable()) return true;
    try {
      return await LocalAuthentication().authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          stickyAuth: true,
          biometricOnly: false,
        ),
      );
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return true; // no platform channel (tests, desktop)
    }
  }

  /// Read the per-account choice and any unexpired grace back from disk.
  static Future<void> _loadGateState() async {
    try {
      final choice = await _store.read(key: _gateKey);
      _gateDecided = choice != null;
      _gateEnabled = choice != '0';
      _gateReadFailed = false;
      final raw = await _store.read(key: _unlockedAtKey);
      _unlockedAt = raw == null ? null : DateTime.tryParse(raw);
    } catch (_) {
      _gateEnabled = true;
      _gateDecided = false;
      _gateReadFailed = true;
      _unlockedAt = null;
    }
  }

  /// Decide the gate for an account that has never decided it, once.
  ///
  /// Called with the answer to the profile lookup. An account that already
  /// has a traveller card has been living with the lock ON, since that was
  /// the default, so it keeps it; one with no card has nothing to lock yet
  /// and starts with it OFF. Returns true when the caller should ask now --
  /// once, for the account that keeps its lock -- and false otherwise,
  /// including whenever the gate was already decided.
  ///
  /// A stored choice always wins: this writes only where nothing was stored.
  /// After a read that FAILED it changes memory and writes nothing, because
  /// the keystore may still hold an answer the read could not see. Losing a
  /// write costs only that the next launch decides again.
  ///
  /// [email] is the account the lookup was about. A lookup still in flight
  /// across a sign-out and a sign-in as someone else would otherwise decide
  /// the NEXT account's lock from the previous account's profile.
  static Future<bool> settleGateDefault(
      {required String email, required bool hasProfile}) async {
    await _gateLoad;
    if (email.trim().toLowerCase() != (_account ?? '')) return false;
    if (_gateDecided) return false;
    final key = _gateKey;
    final was = _gateEnabled;
    _gateEnabled = hasProfile;
    _gateDecided = true;
    if (_gateEnabled != was) _announce();
    if (!_gateReadFailed) {
      try {
        await _store.write(key: key, value: hasProfile ? '1' : '0');
      } catch (_) {}
    }
    return hasProfile;
  }

  static bool get isUnlocked {
    if (!_gateEnabled) return true;
    final at = _unlockedAt;
    if (at == null) return false;
    if (DateTime.now().difference(at) > _unlockWindow) {
      lock();
      return false;
    }
    return true;
  }

  /// Verify the device holder before keys are used.
  ///
  /// On a device with no screen lock there is nothing to challenge with, so
  /// this allows the work rather than making Connect unusable.
  static Future<bool> unlock({String reason = 'Unlock your messages'}) async {
    // Switched off: there is nothing to answer.
    if (!_gateEnabled) return true;
    // Deliberately does NOT push the timestamp forward. The day runs from
    // the challenge that was answered, not from the last time the app
    // happened to look.
    if (isUnlocked) return true;
    if (!await BiometricAvailability.isAvailable()) {
      await _markUnlocked();
      return true;
    }
    bool ok;
    try {
      ok = await LocalAuthentication().authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          stickyAuth: true,
          // PIN/pattern must be allowed: locking someone out of their own
          // conversations because a fingerprint sensor is wet helps nobody.
          biometricOnly: false,
        ),
      );
    } on PlatformException {
      ok = false;
    } on MissingPluginException {
      ok = true; // no platform channel (tests, desktop)
    }
    if (ok) await _markUnlocked();
    return ok;
  }

  /// Record the answer, in memory and on disk.
  ///
  /// Both success paths go through here. The no-screen-lock path used to set
  /// only the field, so on those devices the day was really a session -- a
  /// difference nobody would notice until they wondered why one phone asked
  /// again and another did not.
  static Future<void> _markUnlocked() async {
    _unlockedAt = DateTime.now();
    _announce();
    try {
      await _store.write(
          key: _unlockedAtKey, value: _unlockedAt!.toIso8601String());
    } catch (_) {}
  }

  /// Forget the verification and drop the keys from memory.
  ///
  /// [onLock] lets the voice-note cache clear itself here without this file
  /// having to know about temp directories. Locking used to leave decrypted
  /// `.m4a` copies on disk: the keys were gone, but the clips they had opened
  /// were not.
  static final List<void Function()> onLock = [];

  static void lock() {
    _unlockedAt = null;
    _master = null;
    _chatKeys.clear();
    _dropGroupKeys();
    for (final f in onLock) {
      try {
        f();
      } catch (_) {}
    }
    _announce();
  }

  // ── Account binding ───────────────────────────────────────────────────────

  /// Point the crypto at an account. Keys are per-account, so switching
  /// travellers must never carry one person's keys into another's session.
  /// The gate-state read currently in flight, if any.
  ///
  /// The early return below fires whenever the account is unchanged, and
  /// `_account` is assigned BEFORE the storage read is awaited -- so a second
  /// caller arriving while the first is still reading used to sail straight
  /// past with `_gateEnabled` sitting on its locked-by-default placeholder.
  /// That placeholder is deliberately the safe answer for a lock, but it is
  /// the WRONG answer for someone who switched the lock off, and it is what
  /// made Connect demand a fingerprint from people who had turned it off.
  static Future<void>? _gateLoad;

  static Future<void> bindAccount(String? email) async {
    final next = (email ?? '').trim().toLowerCase();
    if (next == (_account ?? '')) {
      // Already bound, or binding right now. Wait for the real answer rather
      // than letting the caller read the placeholder.
      await _gateLoad;
      return;
    }
    _account = next.isEmpty ? null : next;
    _master = null;
    _chatKeys.clear();
    _dropGroupKeys();
    _unlockedAt = null;
    // Default to LOCKED for the window between here and the read below.
    // `_gateEnabled` is static: without this, signing in as someone who
    // locks their messages, on a phone where the previous person had the
    // lock switched off, left `isUnlocked` answering true until storage came
    // back — and a fast tap on Connect got in during that gap. Undecided
    // too, so nothing prompts on the placeholder either.
    _gateEnabled = true;
    _gateDecided = false;
    _gateReadFailed = false;
    // The choice and any unexpired grace belong to the account and outlive
    // the process, so they are read back rather than defaulted.
    final load = _loadGateState();
    _gateLoad = load;
    await load;
  }

  /// Wipe this device's cached keys. Nothing is lost — they come back from the
  /// server on the next sign-in — so this is safe to call on sign-out.
  static Future<void> forgetCachedKeys() async {
    final keys = List<int>.from(_chatKeys.keys);
    lock();
    try {
      await _store.delete(key: _unlockedAtKey);
      await _store.delete(key: _masterCacheKey);
      await _store.delete(key: _groupCacheKey);
      for (final id in keys) {
        await _store.delete(key: _chatCacheKey(id));
      }
    } catch (_) {}
  }

  // ── Key retrieval ─────────────────────────────────────────────────────────

  /// The master key: cache, then keystore, then server.
  ///
  /// The server is the source of truth. The two caches in front of it exist so
  /// that opening a conversation does not wait on the network.
  static Future<Uint8List?> _masterKey() async {
    if (_master != null) return _master;
    final account = _account;
    if (account == null) return null;

    try {
      final cached = await _store.read(key: _masterCacheKey);
      if (cached != null && cached.isNotEmpty) {
        return _master = base64Decode(cached);
      }
    } catch (_) {
      // A keystore that will not read is no longer fatal: fall through to the
      // server, which holds the same key. This is exactly the failure that
      // used to destroy a device's whole history.
    }

    try {
      final res = await http.pinnedClient.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/master-key'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode({'email': account}),
      );
      if (res.statusCode != 200) return null;
      final raw = (jsonDecode(res.body)['master_key'] ?? '').toString();
      if (raw.isEmpty) return null;
      _master = base64Decode(raw);
      try {
        await _store.write(key: _masterCacheKey, value: raw);
      } catch (_) {}
      return _master;
    } catch (e) {
      debugPrint('master key unavailable: $e');
      return null;
    }
  }

  /// The key for one conversation. Same lookup order as the master key.
  static Future<Uint8List?> _chatKey(int matchId) async {
    final held = _chatKeys[matchId];
    if (held != null) return held;
    final account = _account;
    if (account == null) return null;

    try {
      final cached = await _store.read(key: _chatCacheKey(matchId));
      if (cached != null && cached.isNotEmpty) {
        return _chatKeys[matchId] = base64Decode(cached);
      }
    } catch (_) {}

    // Ask for the master key first: a session that cannot produce one has no
    // business holding chat keys either, and asking now gives a clearer
    // failure than a decrypt that quietly returns nothing.
    if (await _masterKey() == null) return null;

    try {
      final res = await http.pinnedClient.post(
        Uri.parse('${ApiConfig.baseUrl}/api/connect/chat/$matchId/key'),
        headers: {
          'Content-Type': 'application/json',
          ...await AuthService.authHeaders(),
        },
        body: jsonEncode({'email': account}),
      );
      if (res.statusCode != 200) return null;
      final raw = (jsonDecode(res.body)['chat_key'] ?? '').toString();
      if (raw.isEmpty) return null;
      final key = base64Decode(raw);
      _chatKeys[matchId] = key;
      try {
        await _store.write(key: _chatCacheKey(matchId), value: raw);
      } catch (_) {}
      return key;
    } catch (e) {
      debugPrint('chat key unavailable for $matchId: $e');
      return null;
    }
  }

  /// Fetch the master key now, so the first conversation opened does not wait
  /// on the network — and, on a first sign-in, so the key exists at all.
  static Future<void> warmUp() async => _masterKey();

  /// True when this conversation can be read and written.
  ///
  /// Callers use it to decide whether to show the padlock, rather than
  /// inferring it from a decrypt that happened to work.
  /// True when this conversation can be read and written.
  ///
  /// Returns false while the gate is shut rather than fetching the key, which
  /// is what it used to do -- so opening a locked thread quietly refetched
  /// and re-cached the very key [lock] had just evicted, and `lock`'s "drop
  /// the keys" contract did not survive the next screen.
  static Future<bool> ready(int matchId) async {
    if (!isUnlocked) return false;
    return await _chatKey(matchId) != null;
  }

  // ── Sealing ───────────────────────────────────────────────────────────────

  /// Seal [text] for conversation [matchId]. Null if the key is unavailable —
  /// the caller then sends in the clear rather than dropping the message.
  static Future<String?> encrypt(int matchId, String text) async {
    final sealed = await encryptBytes(matchId, utf8.encode(text));
    return sealed == null ? null : base64Encode(sealed);
  }

  /// Seal arbitrary bytes — a voice recording, in practice.
  ///
  /// Kept binary rather than base64 because audio is large enough that the
  /// 33% tax would be paid in bucket storage and in mobile data, twice.
  static Future<Uint8List?> encryptBytes(int matchId, List<int> data) async {
    if (!isUnlocked) throw const ConnectLockedException();
    final key = await _chatKey(matchId);
    if (key == null) return null;
    try {
      return await _seal(key, data);
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List> _seal(Uint8List key, List<int> data) async {
    final box = await _cipher.encrypt(data, secretKey: SecretKey(key));
    // [nonceLen][nonce][macLen][mac][cipher]
    final out = BytesBuilder()
      ..addByte(box.nonce.length)
      ..add(box.nonce)
      ..addByte(box.mac.bytes.length)
      ..add(box.mac.bytes)
      ..add(box.cipherText);
    return out.toBytes();
  }

  /// Open a sealed message. Null when it cannot be read.
  static Future<String?> decrypt(int matchId, String blob) async {
    try {
      final clear = await decryptBytes(matchId, base64Decode(blob));
      return clear == null ? null : utf8.decode(clear);
    } on ConnectLockedException {
      // Not the same as null. Null means this device holds no key, which is
      // permanent and tells the reader to reinstall; locked is answered by
      // the prompt. Swallowing one into the other is how a security gate
      // turns into a confusing error message.
      rethrow;
    } catch (_) {
      return null; // not valid base64, or not valid UTF-8 underneath
    }
  }

  /// Open sealed bytes. Null when they cannot be read on this device.
  ///
  /// Gated on [isUnlocked], which [encryptBytes] already was and this was not.
  /// The asymmetry had it exactly backwards. Sealing a message is not what a
  /// borrowed phone gets used for -- READING one is, and reading was the path
  /// with no check on it, so dismissing the prompt with Back left every
  /// conversation open. The prompt looked like a gate and guarded nothing.
  static Future<Uint8List?> decryptBytes(int matchId, List<int> blob) async {
    if (!isUnlocked) throw const ConnectLockedException();
    final key = await _chatKey(matchId);
    return key == null ? null : _open(key, blob);
  }

  /// Null when [key] does not open it, or it is not a sealed blob at all.
  static Future<Uint8List?> _open(Uint8List key, List<int> blob) async {
    try {
      var i = 0;
      final nLen = blob[i++];
      final nonce = blob.sublist(i, i + nLen);
      i += nLen;
      final mLen = blob[i++];
      final mac = blob.sublist(i, i + mLen);
      i += mLen;
      final clear = await _cipher.decrypt(
        SecretBox(blob.sublist(i), nonce: nonce, mac: Mac(mac)),
        secretKey: SecretKey(key),
      );
      return Uint8List.fromList(clear);
    } catch (_) {
      return null;
    }
  }

  // ── Groups ────────────────────────────────────────────────────────────────
  // A group has one key for each version, and a new version whenever somebody
  // leaves. Everybody in it is given the same ones, by the server, so this is
  // no more end-to-end than the rest. Neither of these ever answers with
  // "no key, so send it as it is": a group takes sealed words only.

  /// Seal [text] with the key the group uses now, as far as this phone knows.
  ///
  /// The server answers `key_changed` when it uses another by now. Then
  /// [refreshGroupKey], seal the words again and send them once more.
  ///
  /// Throws [ConnectLockedException], and [GroupFailure] when there is no key
  /// and none can be fetched.
  static Future<({String text, int keyVersion})> encryptGroup(
      String ref, String text) async {
    var held = await _groupKeysOf(ref);
    if (held.keys[held.version] == null) held = await _groupKeysOf(ref, null, true);
    final key = held.keys[held.version];
    if (key == null) throw const GroupFailure(GroupFailure.serverMessage);
    return (
      text: base64Encode(await _seal(key, utf8.encode(text))),
      keyVersion: held.version,
    );
  }

  /// Open words sealed with the group's key of [version]. Null when they cannot
  /// be read for good. Throws [ConnectLockedException], and [GroupFailure] when
  /// the key could not be fetched just now, which is worth another try later
  /// and not one for each message on the screen.
  static Future<String?> decryptGroup(
      String ref, int version, String blob) async {
    final key = (await _groupKeysOf(ref, version)).keys[version];
    if (key == null) return null;
    try {
      final clear = await _open(key, base64Decode(blob));
      return clear == null ? null : utf8.decode(clear);
    } on FormatException {
      return null;
    }
  }

  /// Ask the server again which key the group uses.
  static Future<void> refreshGroupKey(String ref) =>
      _groupKeysOf(ref, null, true);

  /// The group's keys: from memory, then the keystore, then the server, which is
  /// asked when this phone has never heard of [version], or when [fresh].
  static Future<_GroupKeys> _groupKeysOf(String ref,
      [int? version, bool fresh = false]) async {
    if (!isUnlocked) throw const ConnectLockedException();
    final then = _dropped;
    if (!_groupKeysRead) await _readGroupKeys();
    if (then != _dropped) throw const ConnectLockedException();
    final held = _groupKeys[ref];
    if (!fresh &&
        held != null &&
        (version == null ||
            held.keys.containsKey(version) ||
            // Asked already since the app was opened, and it has none.
            (held.asked && version <= held.version))) {
      return held;
    }
    // One request, however many messages are waiting for it.
    final fetch = _groupFetches[ref] ??= _fetchGroupKeys(ref);
    try {
      return await fetch;
    } finally {
      if (identical(_groupFetches[ref], fetch)) _groupFetches.remove(ref);
    }
  }

  static Future<_GroupKeys> _fetchGroupKeys(String ref) async {
    final then = _dropped;
    final answer = await const GroupApi().keys(ref);
    // Locked meanwhile, or somebody else is signed in.
    if (then != _dropped) throw const ConnectLockedException();
    final got = _GroupKeys.read(answer.version, answer.keys, asked: true);
    _groupKeys[ref] = got;
    unawaited(_writeGroupKeys());
    return got;
  }

  static Future<void> _readGroupKeys() async {
    final then = _dropped;
    Object? found;
    try {
      found = jsonDecode(await _store.read(key: _groupCacheKey) ?? '{}');
    } catch (_) {
      // Unreadable is as good as empty: the server has them all.
    }
    if (then != _dropped) return;
    _groupKeysRead = true;
    if (found is! Map) return;
    for (final MapEntry(key: ref, :value) in found.entries) {
      if (value case {'version': final int version, 'keys': final Map keys}) {
        _groupKeys.putIfAbsent(
            '$ref',
            () => _GroupKeys.read(version, {
                  for (final MapEntry(:key, :value) in keys.entries)
                    if (int.tryParse('$key') case final int number
                        when value is String)
                      number: value,
                }));
      }
    }
  }

  static Future<void> _writeGroupKeys() async {
    try {
      await _store.write(
          key: _groupCacheKey,
          value: jsonEncode({
            for (final MapEntry(key: ref, value: held) in _groupKeys.entries)
              ref: {
                'version': held.version,
                'keys': {
                  for (final MapEntry(:key, :value) in held.keys.entries)
                    '$key': base64Encode(value),
                },
              },
          }));
    } catch (_) {}
  }

  static void _dropGroupKeys() {
    _dropped++;
    _groupKeys.clear();
    _groupFetches.clear();
    _groupKeysRead = false;
  }

  /// A short code identifying this conversation's key.
  ///
  /// Shown so two people can confirm they are on the same key. It is NOT the
  /// safety number of an end-to-end system: the server issues the key, so this
  /// detects a conversation that has been re-keyed, not a server that is
  /// listening. The wording in the UI must not overstate it.
  static Future<String?> keyFingerprint(int matchId) async {
    if (!isUnlocked) return null;
    final key = await _chatKey(matchId);
    if (key == null) return null;
    final digest = await Sha256().hash(key);
    final digits = digest.bytes
        .take(6)
        .map((b) => (b % 100).toString().padLeft(2, '0'))
        .join();
    final groups = <String>[];
    for (var i = 0; i < digits.length; i += 4) {
      groups.add(digits.substring(i, i + 4 > digits.length ? digits.length : i + 4));
    }
    return groups.join(' ');
  }
}

/// One group's keys, as far as this phone may have them.
class _GroupKeys {
  /// The version words are sealed with now.
  final int version;
  final Map<int, Uint8List> keys;

  /// The server said so since the app was opened, and not only the keystore.
  final bool asked;

  const _GroupKeys(this.version, this.keys, this.asked);

  /// What is not a key of ours is left out, as if it had not been sent.
  factory _GroupKeys.read(int version, Map<int, String> keys,
      {bool asked = false}) {
    final read = <int, Uint8List>{};
    for (final MapEntry(:key, :value) in keys.entries) {
      try {
        final raw = base64Decode(value);
        if (raw.length == 32) read[key] = raw;
      } on FormatException {
        continue;
      }
    }
    return _GroupKeys(version, read, asked);
  }
}

/// Thrown when a key is asked to do work before the person holding the phone
/// has been verified.
///
/// Deliberately not folded into the "returns null" path that means *no key
/// available*: that path falls back to sending in the clear, and a locked
/// device silently downgrading to plaintext would be the worst outcome.
class ConnectLockedException implements Exception {
  const ConnectLockedException();
  @override
  String toString() => 'Connect keys are locked';
}
