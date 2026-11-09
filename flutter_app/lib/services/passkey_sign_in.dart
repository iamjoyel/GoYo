import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../api_config.dart';
import 'json_body.dart';
import 'passkey_store.dart';
import 'secure_http.dart' as http;

/// What the account lookup behind a passkey sign-in says about the passkey.
enum PasskeyVerdict {
  /// The account answered with its profile: sign in.
  live,

  /// 401 from the ownership guard: the token is expired, past its absolute
  /// lifetime, or revoked (`token_version` bumped by a sign-out elsewhere, a
  /// suspension or a deletion). It can never work again.
  refused,

  /// 404 "User not found" from `get_user_profile`: the account was purged.
  accountGone,

  /// No verdict: a 429, a 5xx, a timeout, no connection, a 404 that is not
  /// the route's, a 200 that is not the profile. The passkey is kept.
  unreachable,
}

/// The lookup's verdict, and the profile when it is [PasskeyVerdict.live].
class PasskeyLookup {
  const PasskeyLookup(this.verdict, [this.profile]);

  final PasskeyVerdict verdict;
  final Map<String, dynamic>? profile;
}

/// The `detail` get_user_profile answers when no row holds the email.
const _userNotFound = 'User not found';

/// What [status] and [body] from `GET /api/app/user/{email}` say.
///
/// Only two answers prove a passkey dead, and they are named here so no other
/// ever deletes one. Any 401 counts, since only the auth layer sends one (the
/// ownership guard, refusing the token); a 404 counts only with the route's
/// own detail, since a proxy or a route table mid-deploy answers 404 too.
PasskeyVerdict passkeyVerdictFor(int status, String body) {
  if (status == 200) {
    return decodeJsonMap(body) == null
        ? PasskeyVerdict.unreachable
        : PasskeyVerdict.live;
  }
  if (status == 401) return PasskeyVerdict.refused;
  if (status == 404 && detailFrom(body) == _userNotFound) {
    return PasskeyVerdict.accountGone;
  }
  return PasskeyVerdict.unreachable;
}

/// The account lookup a passkey sign-in makes, and the passkey's fate.
///
/// Any answer but 200 used to delete the passkey and say the account was no
/// longer available, so a 502 during a deploy, a 429 from the limiter or a
/// database blip destroyed a working credential. A network failure is not a
/// fact about the account.
class PasskeySignIn {
  PasskeySignIn._();
  static final PasskeySignIn instance = PasskeySignIn._();

  /// The pinned client in production. `late` so a test swaps it first.
  @visibleForTesting
  late http.Client client = http.pinnedClient;

  static const kTimeout = Duration(seconds: 20);
  @visibleForTesting
  Duration timeout = kTimeout;

  /// Looks [record]'s account up with [record]'s token, and clears the
  /// passkey only when the answer proves it dead. Never throws.
  Future<PasskeyLookup> check(PasskeyRecord record) async {
    final lookup = await _lookUp(record);
    if (lookup.verdict == PasskeyVerdict.refused ||
        lookup.verdict == PasskeyVerdict.accountGone) {
      // Only the passkey that was judged: one enrolled again while the
      // lookup was out holds a different token, and nothing was said of it.
      final current = await PasskeyStore.instance.read();
      if (current != null && current.token == record.token) {
        await PasskeyStore.instance.clear();
      }
    }
    return lookup;
  }

  Future<PasskeyLookup> _lookUp(PasskeyRecord record) async {
    try {
      // The token goes explicitly, not through session_token: a lookup that
      // fails then leaves no half-session behind.
      final res = await client.get(
          Uri.parse('${ApiConfig.baseUrl}/api/app/user/${record.email}'),
          headers: {'Authorization': 'Bearer ${record.token}'}).timeout(timeout);
      final verdict = passkeyVerdictFor(res.statusCode, res.body);
      return PasskeyLookup(verdict,
          verdict == PasskeyVerdict.live ? decodeJsonMap(res.body) : null);
    } catch (_) {
      return const PasskeyLookup(PasskeyVerdict.unreachable);
    }
  }

  /// Back to the real network and timeout. A singleton, so one test's seams
  /// would otherwise reach the next.
  @visibleForTesting
  void resetForTest() {
    client = http.pinnedClient;
    timeout = kTimeout;
  }
}
