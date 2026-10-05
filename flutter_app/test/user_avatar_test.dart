import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/people_cache.dart';
import 'package:flutter_app/widgets/user_avatar.dart';

/// UserAvatar (every traveller's face in Connect) decoded the full original
/// for a 48 px circle and kept nothing on disk. It now asks for the variant
/// its size needs, decodes at its own diameter, and keeps the copy.
void main() {
  final cdn = ApiConfig.mediaBase;

  setUp(() => PeopleCache.override = _HangingManager());
  tearDown(() => PeopleCache.override = null);

  Future<void> pump(WidgetTester tester, Widget avatar) => tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 3),
          child: MaterialApp(home: Scaffold(body: Center(child: avatar))),
        ),
      );

  CachedNetworkImage image(WidgetTester tester) =>
      tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage).first);

  testWidgets('a chat-row avatar asks for the thumb, decoded at its diameter',
      (tester) async {
    await pump(tester, const UserAvatar(path: '/uploads/ada.jpg', radius: 24));
    expect(image(tester).imageUrl, '$cdn/ada_th.webp');
    expect(image(tester).memCacheWidth, 144, reason: '48 px at 3x');
    expect(image(tester).maxWidthDiskCache, 320,
        reason: "the thumb's own disk entry: capped at the diameter, every "
            'avatar size kept another resized copy of the same face');
  });

  testWidgets('a large avatar asks for medium, never past its cap',
      (tester) async {
    await pump(tester, const UserAvatar(path: '/uploads/ada.jpg', radius: 160));
    expect(image(tester).imageUrl, '$cdn/ada_md.webp');
    expect(image(tester).memCacheWidth, 800);
  });

  testWidgets('a caller can keep its own placeholder', (tester) async {
    await pump(tester,
        const UserAvatar(path: null, radius: 24, placeholder: Text('A')));
    expect(find.text('A'), findsOneWidget);
    expect(find.byType(CachedNetworkImage), findsNothing);
  });

  testWidgets('no path shows the person icon and asks for nothing',
      (tester) async {
    await pump(tester, const UserAvatar(path: '', radius: 24));
    expect(find.byIcon(Icons.person_rounded), findsOneWidget);
    expect(find.byType(CachedNetworkImage), findsNothing);
  });

  testWidgets('loading shows the placeholder, not a spinner per avatar',
      (tester) async {
    await pump(tester, const UserAvatar(path: '/uploads/ada.jpg', radius: 24));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}

class _HangingManager extends Fake implements ImageCacheManager {
  @override
  Stream<FileResponse> getImageFile(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
    int? maxHeight,
    int? maxWidth,
  }) =>
      StreamController<FileResponse>().stream;

  @override
  Stream<FileResponse> getFileStream(String url,
          {String? key, Map<String, String>? headers, bool withProgress = false}) =>
      StreamController<FileResponse>().stream;
}
