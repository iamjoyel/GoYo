import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/services/people_cache.dart';
import 'package:flutter_app/widgets/people_image.dart';

/// Photos of people went through `Image.network` on the full original: no
/// disk cache, no size variant, no decode cap, and a hand-built
/// `'${ApiConfig.baseUrl}$path'` that cost a 302 through our own API. These
/// pin what PeopleImage asks for instead — the variant for the size it
/// paints, on the CDN, from the people store — and the fallback to the full
/// original for uploads that have no variants (older ones, GIFs).
///
/// The builders are read off the widget and run directly: nothing here
/// touches the network or sqflite.
void main() {
  final cdn = ApiConfig.mediaBase;

  setUp(() => PeopleCache.override = _HangingManager());
  tearDown(() => PeopleCache.override = null);

  Future<BuildContext> pump(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
    return tester.element(find.byWidget(child));
  }

  CachedNetworkImage outer(WidgetTester tester) =>
      tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage).first);

  testWidgets('a thumb is the CDN _th.webp, capped at 320, from the people store',
      (tester) async {
    await pump(tester,
        const PeopleImage(path: '/uploads/ada.jpg', size: ImageVariant.thumb));
    final img = outer(tester);
    expect(img.imageUrl, '$cdn/ada_th.webp');
    expect(img.memCacheWidth, 320);
    expect(img.maxWidthDiskCache, 320);
    expect(identical(img.cacheManager, PeopleCache.manager), isTrue);
  });

  testWidgets('a variant that fails falls back to the full original',
      (tester) async {
    final ctx = await pump(tester,
        const PeopleImage(path: '/uploads/ada.gif', size: ImageVariant.thumb));
    final fallback = outer(tester).errorWidget!(ctx, '', Exception('404'));
    expect(fallback, isA<CachedNetworkImage>());
    expect((fallback as CachedNetworkImage).imageUrl, '$cdn/ada.gif',
        reason: 'a GIF or a pre-variant upload has no _th.webp');
    expect(identical(fallback.cacheManager, PeopleCache.manager), isTrue);
  });

  testWidgets('medium previews the thumb; full previews medium',
      (tester) async {
    var ctx = await pump(tester,
        const PeopleImage(path: '/uploads/ada.jpg', size: ImageVariant.medium));
    expect(outer(tester).imageUrl, '$cdn/ada_md.webp');
    expect(outer(tester).memCacheWidth, 800);
    var preview = outer(tester).placeholder!(ctx, '') as CachedNetworkImage;
    expect(preview.imageUrl, '$cdn/ada_th.webp');
    expect(preview.maxWidthDiskCache, 320,
        reason: "the thumb's own disk key, so one already loaded is reused");

    ctx = await pump(tester,
        const PeopleImage(path: '/uploads/bo.jpg', size: ImageVariant.full));
    expect(outer(tester).imageUrl, '$cdn/bo.jpg');
    expect(outer(tester).memCacheWidth, isNull);
    preview = outer(tester).placeholder!(ctx, '') as CachedNetworkImage;
    expect(preview.imageUrl, '$cdn/bo_md.webp',
        reason: 'the deck card has usually cached the medium already');
  });

  testWidgets('a provider URL has no variants: no preview, no second try',
      (tester) async {
    const google = 'https://lh3.googleusercontent.com/a/abc=s96-c';
    final ctx = await pump(
        tester,
        const PeopleImage(
            path: google,
            size: ImageVariant.medium,
            placeholder: Text('initial')));
    expect(outer(tester).imageUrl, google);
    expect(outer(tester).placeholder!(ctx, ''), isNot(isA<CachedNetworkImage>()));
    expect(outer(tester).errorWidget!(ctx, '', Exception('x')),
        isNot(isA<CachedNetworkImage>()));
  });

  testWidgets('an own-host absolute URL is sized like a relative one',
      (tester) async {
    await pump(
        tester,
        PeopleImage(
            path: '${ApiConfig.baseUrl}/uploads/ada.jpg',
            size: ImageVariant.thumb));
    expect(outer(tester).imageUrl, '$cdn/ada_th.webp',
        reason: 'mediaUrl passes absolute URLs through, so the variant was '
            'silently the full original');
  });

  testWidgets('once every copy fails, a caller can show nothing at all',
      (tester) async {
    final ctx = await pump(
        tester,
        const PeopleImage(
            path: '/uploads/ada.jpg',
            size: ImageVariant.full,
            placeholder: Text('loading'),
            failed: SizedBox.shrink()));
    expect(outer(tester).errorWidget!(ctx, '', Exception('404')),
        isA<SizedBox>(),
        reason: 'the profile hero collapses rather than leave an empty block');
    expect(find.text('loading'), findsOneWidget,
        reason: 'the placeholder still holds the space while it loads');
  });

  testWidgets('no path paints the placeholder and asks for nothing',
      (tester) async {
    await pump(
        tester,
        const PeopleImage(
            path: null, size: ImageVariant.thumb, placeholder: Text('initial')));
    expect(find.byType(CachedNetworkImage), findsNothing);
    expect(find.text('initial'), findsOneWidget);
  });
}

/// Never answers, so every image stays loading and nothing reports an error.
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
