import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/widgets/place_image.dart';

/// A GIF is stored as its original only: there is no `_th` or `_md` copy of
/// it, so a thumb of one 404'd and the traveller's photo showed as a broken
/// icon on the spot card. A missing variant now falls back to the original.
void main() {
  testWidgets('a thumb that is not there falls back to the original',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: PlaceImage(path: '/uploads/loop.gif', size: ImageVariant.thumb),
      ),
    ));
    final ctx = tester.element(find.byType(PlaceImage));
    final outer =
        tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage).first);
    expect(outer.imageUrl,
        ApiConfig.mediaUrl('/uploads/loop.gif', variant: ImageVariant.thumb));

    final fallback = outer.errorWidget!(ctx, outer.imageUrl, Exception('404'))
        as CachedNetworkImage;
    expect(fallback.imageUrl,
        ApiConfig.mediaUrl('/uploads/loop.gif', variant: ImageVariant.full));
    expect(fallback.memCacheWidth, 320, reason: "still decoded at a thumb's size");
  });

  testWidgets('the full size has nothing to fall back to', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: PlaceImage(path: '/uploads/loop.gif', size: ImageVariant.full),
      ),
    ));
    final ctx = tester.element(find.byType(PlaceImage));
    final outer =
        tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage).first);
    final shown = outer.errorWidget!(ctx, outer.imageUrl, Exception('404'));
    expect(shown, isNot(isA<CachedNetworkImage>()));
  });

  testWidgets('a caller can cap the full-size decode and say what a failure '
      'looks like', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlaceImage(
          path: '/uploads/loch.jpg',
          size: ImageVariant.full,
          decodeWidth: 1080,
          errorBuilder: (_) => const Text('nope'),
        ),
      ),
    ));
    final ctx = tester.element(find.byType(PlaceImage));
    final outer =
        tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage).first);
    expect(outer.memCacheWidth, 1080);
    expect(outer.maxWidthDiskCache, isNull,
        reason: 'the disk keeps the whole file; only the decode is capped');
    final shown = outer.errorWidget!(ctx, outer.imageUrl, Exception('x'));
    expect((shown as Text).data, 'nope');
  });
}
