import 'package:shared_preferences/shared_preferences.dart';

import 'session_guard.dart' show readSessionClaims;
import 'session_token_store.dart';

/// Which account the phone is signed in as, by the server's id for it
/// (`users.id`): the key every on-device store is partitioned by.
///
/// The address is not a key. An account can be renamed, or deleted, and
/// another account can then take its old address. Local data keyed by the
/// address was handed to whoever signed in with it next on the same phone:
/// their predecessor's Nearby conversations, trips and queued work.
///
/// The id is the server's, never one the phone works out. It is the `uid`
/// claim of the session token the server minted, and, where the server also
/// answers with the account itself (sign-in), that answer's `id` must agree.
/// The token's signature is not checked here; it does not need to be: the
/// server refuses a token that is not its own, and nothing here grants access
/// to anything the server holds. It only decides which local files to open.
///
/// Unknown (signed out, or a token from before tokens named their account)
/// means no account: nothing is opened and nothing is kept for it.
class AccountIdentity {
  AccountIdentity._();

  /// The signed-in account's id, beside `user_email`. Removed with the rest
  /// of the session (SessionGuard's session keys, sign-out's wipe).
  static const prefsKey = 'account_id';

  /// The account [prefs] say is signed in, or null when it is unknown.
  static int? stored(SharedPreferences prefs) => _valid(prefs.get(prefsKey));

  /// The account a session [token] was minted for, or null when it does not
  /// say (a legacy token, or not a token).
  static int? ofToken(String token) => readSessionClaims(token)?.uid;

  /// The account a sign-in answered with: the token's own claim, checked
  /// against the id the server sent with it ([reported], `user.id` or the
  /// profile's `id`). Two answers that disagree are no answer.
  static int? resolve(String token, Object? reported) {
    final fromToken = ofToken(token);
    final fromServer = _valid(reported);
    if (fromToken != null && fromServer != null && fromToken != fromServer) {
      return null;
    }
    return fromToken ?? fromServer;
  }

  /// The signed-in account, taken from the session token when prefs do not
  /// say: an install signed in before account ids were recorded. Null when
  /// nobody is signed in, or the token does not name its account. Never
  /// throws; a keystore that cannot be read just now is an unknown account.
  static Future<int?> current() async {
    final prefs = await SharedPreferences.getInstance();
    if (!needsAdopting(prefs)) return stored(prefs);
    final email = (prefs.getString('user_email') ?? '').trim().toLowerCase();
    if (email.isEmpty) return null;
    final String token;
    try {
      token = await SessionTokenStore.instance.read();
    } catch (_) {
      return null;
    }
    final claims = readSessionClaims(token);
    final id = claims?.uid;
    if (id == null || claims!.sub.trim().toLowerCase() != email) return null;
    // Still the session the token was read for, and nobody recorded an
    // account meanwhile (a sign-in, or a renewal).
    if ((prefs.getString('user_email') ?? '').trim().toLowerCase() != email ||
        !needsAdopting(prefs)) {
      return stored(prefs);
    }
    await record(prefs, id);
    return id;
  }

  /// Signed in with no answer on record at all: an install signed in before
  /// account ids were recorded, whose account may be taken from its session
  /// token. Not a sign-in that recorded "unknown" ([record] with null): its
  /// token's claim was already weighed against the server's answer and
  /// found wanting, so it is not adopted afterwards.
  static bool needsAdopting(SharedPreferences prefs) =>
      !prefs.containsKey(prefsKey) &&
      (prefs.getString('user_email') ?? '').trim().isNotEmpty;

  /// Who is signed in, as one value a late reply is held against: the
  /// account and the address together. A request is sent for one session
  /// and may answer in another, and the address alone cannot tell them
  /// apart once it has passed from one account to another -- account A's
  /// reply landed in account B's session at A's old address. Compare the
  /// value read when the request went out with the one read when its reply
  /// lands, with no await between that check and whatever the reply writes.
  ///
  /// The raw stored value, so an install not yet adopted (nothing stored)
  /// differs from one recorded as unknown, and adopting an account mid-way
  /// drops that one reply rather than guessing.
  static String session(SharedPreferences prefs) =>
      '${prefs.get(prefsKey) ?? ''}|'
      '${(prefs.getString('user_email') ?? '').trim().toLowerCase()}';

  /// Record [id] as the signed-in account. Unknown is recorded too, as 0,
  /// which [stored] reads as no account.
  static Future<void> record(SharedPreferences prefs, int? id) =>
      prefs.setInt(prefsKey, id ?? 0);

  static int? _valid(Object? value) {
    final id = switch (value) {
      int v => v,
      double v when v.isFinite && v == v.roundToDouble() => v.toInt(),
      String v => int.tryParse(v.trim()),
      _ => null,
    };
    return id != null && id > 0 ? id : null;
  }
}
