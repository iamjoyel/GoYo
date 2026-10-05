import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Photos of people in Connect went through `Image.network` / `NetworkImage`
/// on the full original, with nothing kept on disk, some on a hand-built
/// `'${ApiConfig.baseUrl}$path'` that cost a 302 through our own API before
/// the CDN. Every one now goes through PeopleImage or UserAvatar.
void main() {
  /// A file's code with comment lines left out.
  String code(String path) => File(path)
      .readAsStringSync()
      .replaceAll('\r\n', '\n')
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('//'))
      .join('\n');

  /// `'${ApiConfig.baseUrl}$url'`: an image path glued to the API host.
  final gluedToApi = RegExp(r'\$\{ApiConfig\.baseUrl\}\$[A-Za-z_]');

  for (final path in [
    'lib/connect_page.dart',
    'lib/connect_search_page.dart',
    'lib/blocked_travellers_page.dart',
  ]) {
    group(path, () {
      test('no Image.network or NetworkImage: nothing kept on disk', () {
        final src = code(path);
        expect(src, isNot(contains('Image.network(')));
        expect(src, isNot(contains('NetworkImage(')));
      });

      test('no image path glued to the API host', () {
        expect(gluedToApi.hasMatch(code(path)), isFalse,
            reason: 'mediaUrl goes straight to the CDN; the API only 302s');
      });
    });
  }

  test("the deck card and the hero ask for the sizes they paint", () {
    final src = code('lib/connect_page.dart');
    expect(src, contains('size: ImageVariant.medium'));
    expect(src, contains('size: ImageVariant.full'));
  });
}
