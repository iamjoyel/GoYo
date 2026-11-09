import 'package:flutter/services.dart';
import 'package:flutter_app/services/avatar_cache.dart';
import 'package:flutter_app/services/passkey_store.dart';
import 'package:flutter_app/services/people_cache.dart';
import 'package:flutter_app/services/session_guard.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A keystore read that fails is not a keystore that is empty. An iOS keychain
/// read before the first unlock (or during prewarming) throws, as can a
/// transient Android keystore error; `read()` used to treat that as a
/// half-record and clear the passkey for good.
///
/// Its own file, on the real method channel rather than
/// `FlutterSecureStorage.setMockInitialValues`, so the read can be made to
/// throw.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final keystore = <String, String>{};
  var failing = false;

  setUp(() {
    keystore
      ..clear()
      ..['goyo_passkey_token'] = 'tok-123';
    failing = false;
    SharedPreferences.setMockInitialValues({
      'goyo_passkey_enabled': true,
      'goyo_passkey_email': 'ada@example.com',
      'goyo_passkey_name': 'Ada',
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final key = (call.arguments as Map)['key'] as String?;
      switch (call.method) {
        case 'read':
          if (failing) {
            throw PlatformException(
                code: 'Unexpected security result code',
                message: 'errSecInteractionNotAllowed');
          }
          return keystore[key];
        case 'write':
          keystore[key!] = (call.arguments as Map)['value'] as String;
          return null;
        case 'delete':
          keystore.remove(key);
          return null;
      }
      return null;
    });
  });

  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));

  test('the channel stub reads the passkey back', () async {
    expect((await PasskeyStore.instance.read())?.token, 'tok-123');
  });

  test('a read that throws keeps the passkey for the next try', () async {
    failing = true;
    expect(await PasskeyStore.instance.read(), isNull,
        reason: 'nothing usable this time');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('goyo_passkey_enabled'), isTrue,
        reason: 'a failed read is no proof the token is gone');
    expect(keystore['goyo_passkey_token'], 'tok-123');

    failing = false;
    expect((await PasskeyStore.instance.read())?.token, 'tok-123');
  });

  test('a wipe for another account keeps the passkey it could not read',
      () async {
    // settleEndedSession clears prefs, where the passkey's metadata lives.
    // Read-then-save brought it back only if the keystore read worked.
    final avatarDisk = AvatarCache.instance.emptyDisk;
    AvatarCache.instance.emptyDisk = () async {};
    PeopleCache.override = _NoDisk();
    addTearDown(() {
      AvatarCache.instance.emptyDisk = avatarDisk;
      PeopleCache.override = null;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(SessionGuard.endedEmailKey, 'ada@example.com');
    await prefs.setString('local_saved_itineraries', '[{"id":-1}]');

    failing = true;
    await SessionGuard.settleEndedSession('bob@example.com');

    expect(prefs.getString('local_saved_itineraries'), isNull,
        reason: "Ada's trips still must not be handed to Bob");
    failing = false;
    final kept = await PasskeyStore.instance.read();
    expect(kept?.email, 'ada@example.com');
    expect(kept?.token, 'tok-123');
  });

  test('a read that finds no token still sweeps the half-record', () async {
    keystore.clear();
    expect(await PasskeyStore.instance.read(), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('goyo_passkey_enabled'), isNull);
  });
}

class _NoDisk extends Fake implements ImageCacheManager {
  @override
  Future<void> emptyCache() async {}
}
