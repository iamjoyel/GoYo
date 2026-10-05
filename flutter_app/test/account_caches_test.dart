import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Sign-out and account deletion wiped prefs, but the caches that hold an
/// account in memory (ApiCache, SavedSpotsStore, the offline visit queue, the
/// avatar's own disk store) outlived the wipe, and the next person to sign in
/// on the phone saw the last one's spots, feed and picture. AccountCaches
/// clears them from both exits, and the order around the wipe matters:
/// ApiCache before it (a request landing in between would write the old body
/// back to disk), SavedSpotsStore after it (its notify would let a page
/// repaint the old account's copy while prefs still named it).
///
/// Also pinned here: the saved IDs have one owner. `/saved-places` is asked
/// for only by SavedSpotsStore and the guest migration, and the old
/// SavedSpotsSync bump, which made every page refetch it, is gone.
void main() {
  /// A file's code with comment lines left out, so an explanatory comment
  /// that names a call cannot satisfy or trip a guard.
  String code(String path) => File(path)
      .readAsStringSync()
      .replaceAll('\r\n', '\n')
      .split('\n')
      .where((line) => !line.trimLeft().startsWith('//'))
      .join('\n');

  String slice(String source, String from, String to) {
    final start = source.indexOf(from);
    expect(start, isNonNegative, reason: '$from not found');
    final end = source.indexOf(to, start);
    expect(end, isNonNegative, reason: '$to not found after $from');
    return source.substring(start, end);
  }

  void expectWrappedWipe(String body, String where) {
    final before = body.indexOf('AccountCaches.clearBeforeWipe()');
    final wipe = body.indexOf('await prefs.clear()');
    final after = body.indexOf('AccountCaches.clearAfterWipe()');
    expect(wipe, isNonNegative, reason: 'prefs.clear() not found in $where');
    expect(before, allOf(isNonNegative, lessThan(wipe)),
        reason: '$where: ApiCache must be cut loose before the wipe, or a '
            'request landing in between writes the old account back to disk');
    expect(after, greaterThan(wipe),
        reason: "$where: SavedSpotsStore's clear notifies; before the wipe a "
            "page reloads the old account's copy from disk");
    expect(body.substring(before, wipe), isNot(contains('await ')),
        reason: '$where: nothing may land between the clear and the wipe');
  }

  test('sign-out clears every account cache around the wipe', () {
    expectWrappedWipe(
      slice(code('lib/main.dart'), 'Future<void> _logOut(',
          'AuthSync.instance.bump();'),
      '_logOut',
    );
  });

  test('account deletion clears them the same way', () {
    expectWrappedWipe(
      slice(code('lib/login_security_page.dart'),
          'await PasskeyStore.instance.clear();', 'AuthSync.instance.bump();'),
      'account deletion',
    );
  });

  test('AccountCaches clears all five', () {
    final body = code('lib/services/account_caches.dart');
    for (final call in [
      'ApiCache.instance.clearMemory()',
      'OfflineVisitQueue.instance.clearForSignOut()',
      'AvatarCache.instance.clear()',
      // Other travellers' faces, seen from this account (fast-open PR 3).
      'PeopleCache.clear()',
      'SavedSpotsStore.instance.clear()',
    ]) {
      expect(body, contains(call));
    }
  });

  test('/saved-places is asked for only by the store and the guest migration',
      () {
    final askers = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => code(f.path).contains('/saved-places'))
        .map((f) => f.path.replaceAll('\\', '/'))
        .toSet();
    expect(askers, {
      'lib/services/saved_spots_store.dart',
      'lib/services/guest_store.dart',
    });
  });

  test('the SavedSpotsSync bump is gone for good', () {
    final users = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => RegExp(r'SavedSpotsSync\.|class SavedSpotsSync')
            .hasMatch(code(f.path)))
        .map((f) => f.path)
        .toList();
    expect(users, isEmpty,
        reason: 'every page reads SavedSpotsStore; a bump made them refetch');
  });
}
