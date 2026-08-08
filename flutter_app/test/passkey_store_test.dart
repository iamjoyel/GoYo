import 'package:flutter_app/services/passkey_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The passkey is a 30-day session token: whether it is stored, migrated and
/// destroyed correctly is the difference between a convenience feature and a
/// credential left lying around.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final store = PasskeyStore.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('no passkey enrolled reads as null', () async {
    expect(await store.read(), isNull);
  });

  test('save then read round-trips the record', () async {
    await store.save(email: 'ada@example.com', name: 'Ada', token: 'tok-123');
    final r = await store.read();
    expect(r, isNotNull);
    expect(r!.email, 'ada@example.com');
    expect(r.name, 'Ada');
    expect(r.token, 'tok-123');
  });

  test('the token never lands in SharedPreferences', () async {
    await store.save(email: 'ada@example.com', name: 'Ada', token: 'tok-123');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('goyo_passkey_token'), isNull,
        reason: 'the whole point is that the credential is not in plain prefs');
    // The non-secret metadata is expected to be there.
    expect(prefs.getString('goyo_passkey_email'), 'ada@example.com');
  });

  test('a legacy plaintext token is migrated into the keystore', () async {
    // An install from before this change: everything in SharedPreferences.
    SharedPreferences.setMockInitialValues({
      'goyo_passkey_enabled': true,
      'goyo_passkey_email': 'ada@example.com',
      'goyo_passkey_name': 'Ada',
      'goyo_passkey_token': 'legacy-tok',
    });

    final r = await store.read();
    expect(r!.token, 'legacy-tok', reason: 'the passkey must keep working');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('goyo_passkey_token'), isNull,
        reason: 'the plaintext copy must be deleted, not just duplicated');
    expect(await store.read(), isNotNull,
        reason: 'and the migrated copy must be readable afterwards');
  });

  test('metadata without a token is treated as no passkey and cleaned up',
      () async {
    // e.g. an Android backup restored prefs but not the keystore entry.
    SharedPreferences.setMockInitialValues({
      'goyo_passkey_enabled': true,
      'goyo_passkey_email': 'ada@example.com',
      'goyo_passkey_name': 'Ada',
    });

    expect(await store.read(), isNull,
        reason: 'a half-record would only fail at the last step of sign-in');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('goyo_passkey_enabled'), isNull,
        reason: 'the dangling metadata should be swept up');
  });

  test('clear removes both the metadata and the keystore token', () async {
    await store.save(email: 'ada@example.com', name: 'Ada', token: 'tok-123');
    await store.clear();

    expect(await store.read(), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('goyo_passkey_enabled'), isNull);
    // Re-enabling metadata alone must not resurrect a usable passkey — proof
    // the token really went, rather than just being hidden by the flag.
    await prefs.setBool('goyo_passkey_enabled', true);
    await prefs.setString('goyo_passkey_email', 'ada@example.com');
    expect(await store.read(), isNull);
  });

  test('isEnabledFor is scoped to one account', () async {
    await store.save(email: 'ada@example.com', name: 'Ada', token: 'tok-123');
    expect(await store.isEnabledFor('ada@example.com'), isTrue);
    expect(await store.isEnabledFor('bob@example.com'), isFalse);
    expect(await store.isEnabledFor(''), isFalse);
  });

  test('the passkey survives a SharedPreferences wipe (sign-out)', () async {
    // Sign-out clears prefs. The token lives in the keystore, so re-writing
    // the metadata afterwards is enough to restore the whole record — this is
    // exactly what MainScreen._logOut does, and why the shortcut now works.
    await store.save(email: 'ada@example.com', name: 'Ada', token: 'tok-123');
    final before = await store.read();

    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    expect(await store.read(), isNull, reason: 'metadata is gone for now');

    await store.save(
        email: before!.email, name: before.name, token: before.token);
    final after = await store.read();
    expect(after!.token, 'tok-123');
    expect(after.email, 'ada@example.com');
  });
}
