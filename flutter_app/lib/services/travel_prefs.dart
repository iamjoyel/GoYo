import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../api_config.dart';
import 'secure_http.dart' as http;

/// The interests and food choices a traveller states once, instead of
/// re-answering the same questions on every trip.
///
/// These live on the DEVICE first. The profile tab is a sign-in gate today,
/// so an account-only version would leave every guest's quick build at zero
/// interests forever -- and a quick build with no interests is exactly the
/// case the planner has least to work with. When there is an account they are
/// pushed to it as well, so they follow the traveller to a new phone.
///
/// A starting point for each build, never a cage: the wizard's own chips stay
/// editable per trip, and editing them there does not rewrite these.
class TravelPrefs {
  final Set<String> interests;
  final Set<String> dietary;

  const TravelPrefs({
    this.interests = const {},
    this.dietary = const {},
  });

  bool get isEmpty => interests.isEmpty && dietary.isEmpty;

  Map<String, dynamic> toJson() => {
        'interests': interests.toList(),
        'dietary': dietary.toList(),
      };

  /// Reads the API's shape defensively -- a missing key, a wrong-typed value
  /// or a stray non-string entry degrades to "no preference" rather than
  /// throwing, the same rule the plan schema follows.
  factory TravelPrefs.fromJson(Map<String, dynamic> json) => TravelPrefs(
        interests: _stringSet(json['interests']),
        dietary: _stringSet(json['dietary']),
      );

  static Set<String> _stringSet(Object? raw) {
    if (raw is! List) return const {};
    return {
      for (final entry in raw)
        if (entry is String && entry.isNotEmpty) entry,
    };
  }
}

/// Reconcile the device's copy with the account's when someone signs in.
///
/// Union, deliberately, rather than "the server wins": a guest who chose
/// three interests before signing in must not watch them disappear at the
/// moment they sign in. Nothing a traveller has actually chosen is ever
/// silently dropped; removing one is something they do on purpose.
TravelPrefs mergeTravelPrefs({
  required TravelPrefs local,
  required TravelPrefs remote,
}) =>
    TravelPrefs(
      interests: {...local.interests, ...remote.interests},
      dietary: {...local.dietary, ...remote.dietary},
    );

const _interestsKey = 'travel_pref_interests';
const _dietaryKey = 'travel_pref_dietary';

Future<TravelPrefs> loadTravelPrefsFromDevice() async {
  final prefs = await SharedPreferences.getInstance();
  return TravelPrefs(
    interests: (prefs.getStringList(_interestsKey) ?? const []).toSet(),
    dietary: (prefs.getStringList(_dietaryKey) ?? const []).toSet(),
  );
}

Future<void> saveTravelPrefsToDevice(TravelPrefs value) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setStringList(_interestsKey, value.interests.toList());
  await prefs.setStringList(_dietaryKey, value.dietary.toList());
}

/// A loaded set of preferences, and whether the account copy was actually
/// reached.
///
/// The two are separate because the screen says out loud where the answers
/// are kept, and "Saved to your account" has to be TRUE when it appears --
/// being signed in is not the same as the save having landed. It was wrong
/// against a server without the endpoint yet, which is exactly the case this
/// distinction exists for.
class TravelPrefsResult {
  final TravelPrefs prefs;
  final bool syncedWithAccount;

  const TravelPrefsResult(this.prefs, {required this.syncedWithAccount});
}

/// The device copy, merged with the account's when there is one.
///
/// The network half is best effort: a traveller offline, or signed out,
/// still gets whatever is on the phone rather than an error or an empty set.
Future<TravelPrefs> loadTravelPrefs({String? email}) async =>
    (await loadTravelPrefsWithStatus(email: email)).prefs;

Future<TravelPrefsResult> loadTravelPrefsWithStatus({String? email}) async {
  final local = await loadTravelPrefsFromDevice();
  if (email == null || email.isEmpty) {
    return TravelPrefsResult(local, syncedWithAccount: false);
  }
  try {
    final res = await http
        .get(Uri.parse('${ApiConfig.baseUrl}/api/app/user/'
            '${Uri.encodeComponent(email)}/travel-prefs'))
        .timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) {
      return TravelPrefsResult(local, syncedWithAccount: false);
    }
    final remote = TravelPrefs.fromJson(
        Map<String, dynamic>.from(jsonDecode(res.body) as Map));
    final merged = mergeTravelPrefs(local: local, remote: remote);

    // Write the merge back so the phone and the account agree from here on --
    // BOTH ways. Writing it only to the device was a real data-loss bug: a
    // traveller who set preferences before the account endpoint existed had
    // them on the phone alone, the screen said "Saved to your account"
    // because the GET had succeeded, and uninstalling took them with it.
    // Nothing ever pushed them up, because nothing but a chip tap did.
    await saveTravelPrefsToDevice(merged);
    if (merged.interests.length != remote.interests.length ||
        merged.dietary.length != remote.dietary.length) {
      // The device knew something the account did not. Best effort, like
      // every other write here: the device copy is already safe.
      unawaited(saveTravelPrefs(merged, email: email));
    }
    return TravelPrefsResult(merged, syncedWithAccount: true);
  } catch (_) {
    return TravelPrefsResult(local, syncedWithAccount: false);
  }
}

/// Serialises saves so two quick taps cannot land out of order.
///
/// Each save writes the WHOLE preference set, so if an earlier call's write
/// finished after a later one's, the later choice was silently discarded --
/// tap 'Castle' then 'Museum' quickly enough and Museum could disappear.
/// Chaining them makes completion order match tap order.
Future<void> _pendingSave = Future<void>.value();

/// Save to the device always, and to the account when there is one.
///
/// The device write happens first and is never conditional on the network:
/// a preference the traveller just set must survive the app closing whether
/// or not the request got through.
/// Returns whether the ACCOUNT copy was updated, so the caller can say
/// something true about where the answers now live.
Future<bool> saveTravelPrefs(TravelPrefs value, {String? email}) {
  final next = _pendingSave.then((_) => _saveTravelPrefs(value, email: email));
  _pendingSave = next.then((_) {}).catchError((_) {});
  return next.catchError((_) => false);
}

Future<bool> _saveTravelPrefs(TravelPrefs value, {String? email}) async {
  await saveTravelPrefsToDevice(value);
  if (email == null || email.isEmpty) return false;
  try {
    final res = await http
        .put(
          Uri.parse('${ApiConfig.baseUrl}/api/app/user/'
              '${Uri.encodeComponent(email)}/travel-prefs'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(value.toJson()),
        )
        .timeout(const Duration(seconds: 10));
    return res.statusCode == 200;
  } catch (_) {
    // Best effort -- the device copy is the one that matters day to day.
    return false;
  }
}
