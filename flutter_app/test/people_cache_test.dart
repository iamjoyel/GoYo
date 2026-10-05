import 'dart:io';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/services/people_cache.dart';

/// Photos of people get a disk store of their own (`goyo_people`): place
/// photos fill the shared cache by the hundred and would push faces out, and
/// a store of its own is one sign-out can empty. These pin the seam tests
/// use (so nothing opens sqflite), that warming ahead never throws, and that
/// clearing reaches the store.
void main() {
  late _FakeManager fake;

  setUp(() {
    fake = _FakeManager();
    PeopleCache.override = fake;
  });

  tearDown(() => PeopleCache.override = null);

  test('the override is the manager every image is handed', () {
    expect(identical(PeopleCache.manager, fake), isTrue);
  });

  test('warm fetches the resized copy the widget will read', () async {
    await PeopleCache.warm('https://cdn/x_md.webp', maxWidth: 800);
    expect(fake.fetched, [('https://cdn/x_md.webp', 800)],
        reason: 'the same maxWidth as the widget, or it warms another key');
  });

  test('warm swallows a failure: it is only ever a head start', () async {
    fake.fail = true;
    await expectLater(PeopleCache.warm('https://cdn/x_md.webp'), completes);
  });

  test('clear empties the store, and a failure does not escape', () async {
    await PeopleCache.clear();
    expect(fake.emptied, 1);
    fake.fail = true;
    await expectLater(PeopleCache.clear(), completes);
  });

  test('the real store is an ImageCacheManager called goyo_people', () {
    // Read from source: constructing it opens sqflite. CachedNetworkImage
    // asserts an ImageCacheManager whenever maxWidthDiskCache is set.
    final src = File('lib/services/people_cache.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');
    expect(src, contains('extends CacheManager with ImageCacheManager'));
    expect(src, contains("'goyo_people'"));
  });
}

class _FakeManager extends Fake implements ImageCacheManager {
  final fetched = <(String, int?)>[];
  int emptied = 0;
  bool fail = false;

  @override
  Stream<FileResponse> getImageFile(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
    int? maxHeight,
    int? maxWidth,
  }) async* {
    if (fail) throw const SocketException('offline');
    fetched.add((url, maxWidth));
  }

  @override
  Future<void> emptyCache() async {
    if (fail) throw const SocketException('disk');
    emptied++;
  }
}
