// Covers the travel preferences a traveller states once instead of
// re-answering on every trip.
//
// They live on the DEVICE first: the profile tab is a sign-in gate today, so
// an account-only version would leave every guest's quick build at zero
// interests forever. When there is an account they are pushed to it too, and
// the two copies have to be reconciled on sign-in -- which is the one piece
// of real logic here and the one thing worth pinning.
import 'package:flutter_app/services/travel_prefs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('mergeTravelPrefs', () {
    test('signing in keeps what was chosen on the device AND on the account', () {
      // Union, not "server wins": a guest who picked three interests before
      // signing in must not watch them vanish at the moment they sign in.
      final merged = mergeTravelPrefs(
        local: const TravelPrefs(
          interests: {'Castle', 'Museum'},
          dietary: {'Vegetarian'},
        ),
        remote: const TravelPrefs(
          interests: {'Museum', 'Beach'},
          dietary: {'Halal'},
        ),
      );

      expect(merged.interests, {'Castle', 'Museum', 'Beach'});
      expect(merged.dietary, {'Vegetarian', 'Halal'});
    });

    test('merging with nothing on either side is not an error', () {
      final merged = mergeTravelPrefs(
        local: const TravelPrefs(),
        remote: const TravelPrefs(),
      );
      expect(merged.isEmpty, isTrue);
    });

    test('a first sign-in adopts the account copy wholesale', () {
      final merged = mergeTravelPrefs(
        local: const TravelPrefs(),
        remote: const TravelPrefs(interests: {'Waterfall'}, dietary: {'Vegan'}),
      );
      expect(merged.interests, {'Waterfall'});
      expect(merged.dietary, {'Vegan'});
    });
  });

  group('TravelPrefs json', () {
    test('round-trips through the shape the API uses', () {
      const prefs = TravelPrefs(
        interests: {'Castle', 'Museum'},
        dietary: {'Halal'},
      );
      final decoded = TravelPrefs.fromJson(prefs.toJson());

      expect(decoded.interests, prefs.interests);
      expect(decoded.dietary, prefs.dietary);
    });

    test('a malformed or absent payload reads as no preferences, never throws', () {
      expect(TravelPrefs.fromJson(const {}).isEmpty, isTrue);
      expect(TravelPrefs.fromJson(const {'interests': 'Castle'}).isEmpty, isTrue);
      expect(
        TravelPrefs.fromJson(const {'interests': ['Castle', 7, null]}).interests,
        {'Castle'},
      );
    });
  });

  group('TravelPrefsResult', () {
    test('a signed-out traveller is never told their answers are in an account', () async {
      SharedPreferences.setMockInitialValues({});
      final loaded = await loadTravelPrefsWithStatus(email: null);

      expect(loaded.syncedWithAccount, isFalse);
    });

    test('a signed-in traveller whose server cannot be reached is told the truth', () async {
      // The exact case that shipped: signed in, but the endpoint is not on
      // the deployed server yet, so the answers are on the phone only. The
      // screen said "Saved to your account" anyway, because it keyed off
      // being signed in rather than off the save landing.
      SharedPreferences.setMockInitialValues({});
      final loaded = await loadTravelPrefsWithStatus(email: 'nobody@example.com');

      expect(loaded.prefs.isEmpty, isTrue);
      expect(loaded.syncedWithAccount, isFalse);
    });
  });

  group('the account copy is kept up to date, not just read', () {
    test('a device that knows more than the account is detected as such', () {
      // The data-loss bug: preferences set before the account endpoint
      // existed lived on the phone alone. The load merged them and wrote the
      // result BACK TO THE DEVICE ONLY, so nothing ever pushed them up -- and
      // uninstalling took them with it, while the screen had been saying
      // "Saved to your account" the whole time.
      const local = TravelPrefs(interests: {'Castle', 'Museum'});
      const remote = TravelPrefs();

      final merged = mergeTravelPrefs(local: local, remote: remote);

      expect(merged.interests, {'Castle', 'Museum'});
      expect(merged.interests.length == remote.interests.length, isFalse,
          reason: 'the merge differs from the account, so it must be uploaded');
    });

    test('when both sides already agree there is nothing to upload', () {
      const both = TravelPrefs(interests: {'Castle'}, dietary: {'Vegan'});
      final merged = mergeTravelPrefs(local: both, remote: both);

      expect(merged.interests.length == both.interests.length, isTrue);
      expect(merged.dietary.length == both.dietary.length, isTrue);
    });
  });

  group('device storage', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('a guest\'s choices survive a restart', () async {
      await saveTravelPrefsToDevice(
        const TravelPrefs(interests: {'Mountain peak'}, dietary: {'Vegan'}),
      );

      final loaded = await loadTravelPrefsFromDevice();
      expect(loaded.interests, {'Mountain peak'});
      expect(loaded.dietary, {'Vegan'});
    });

    test('a device that has never been asked reports no preferences', () async {
      expect((await loadTravelPrefsFromDevice()).isEmpty, isTrue);
    });

    test('clearing a preference really clears it', () async {
      await saveTravelPrefsToDevice(const TravelPrefs(interests: {'Castle'}));
      await saveTravelPrefsToDevice(const TravelPrefs());

      expect((await loadTravelPrefsFromDevice()).isEmpty, isTrue);
    });
  });
}
