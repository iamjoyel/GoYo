import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What an iPhone tells people when GoYo asks for the camera or their photos.
/// App Review refuses a text that leaves out a use, so each place that opens
/// one is named here with the word that covers it.
void main() {
  final plist = File('ios/Runner/Info.plist').readAsStringSync();

  String said(String key) =>
      RegExp('<key>$key</key>\\s*<string>([^<]*)</string>')
          .firstMatch(plist)!
          .group(1)!;

  /// The files that use [source], relative to lib.
  Set<String> users(Pattern source) => {
        for (final f in Directory('lib').listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              f.readAsStringSync().contains(source))
            f.path.replaceAll('\\', '/').substring('lib/'.length),
      };

  void covers(String key, Map<String, String> uses, Set<String> found) {
    expect(found, uses.keys.toSet(), reason: 'a new use needs its word');
    for (final use in uses.entries) {
      expect(said(key), contains(use.value), reason: use.key);
    }
  }

  test('the camera', () {
    covers(
        'NSCameraUsageDescription',
        {
          'profile_page.dart': 'profile',
          'groups/group_photo.dart': 'group',
          'photo_report_page.dart': 'report',
          'support_chat_page.dart': 'support',
        },
        users('ImageSource.camera'));
  });

  test('the photo library', () {
    covers(
        'NSPhotoLibraryUsageDescription',
        {
          'connect_page.dart': 'profile',
          'explore_page.dart': 'place',
          'groups/group_photo.dart': 'group',
          'profile_page.dart': 'profile',
          'services/visit_photos.dart': 'place',
        },
        users(RegExp(r'ImageSource\.gallery|pickMultiImage')));
    // Both add pictures through visit_photos.dart.
    for (final word in ['report', 'support']) {
      expect(said('NSPhotoLibraryUsageDescription'), contains(word));
    }
  });
}
