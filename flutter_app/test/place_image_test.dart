import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/widgets/place_image.dart';

/// Two small costs in PlaceImage's preview. The sharp photo cross-faded in
/// over cached_network_image's default one-second fade-out, so the soft
/// preview lingered after the real one was ready. And the preview (the
/// thumb) had no disk cap while a real thumb has 320, so the two were
/// different disk entries: a list that already had a spot's thumb
/// downloaded it again to preview the medium photo.
void main() {
  testWidgets('the preview is the thumb under the thumb\'s own keys',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: PlaceImage(path: '/uploads/loch.jpg', size: ImageVariant.medium),
      ),
    ));
    final ctx = tester.element(find.byType(PlaceImage));
    final outer =
        tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage).first);
    expect(outer.fadeOutDuration, GoYoMotion.quick);

    final preview = outer.placeholder!(ctx, '') as CachedNetworkImage;
    expect(preview.imageUrl, ApiConfig.mediaUrl('/uploads/loch.jpg',
        variant: ImageVariant.thumb));
    expect(preview.memCacheWidth, 320);
    expect(preview.maxWidthDiskCache, 320,
        reason: 'the disk key a PlaceImage thumb is stored under');
    expect(preview.fadeOutDuration, GoYoMotion.quick);
  });
}
