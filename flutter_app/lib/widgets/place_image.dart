import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../api_config.dart';
import '../app_theme.dart';

/// The one way a place photo reaches the screen.
///
/// Before this, every site called `Image.network('${ApiConfig.baseUrl}$path')`
/// directly. That meant: no disk cache (every launch re-downloaded every
/// photo), no decode limit (a 1600 px image decoded in full to fill a 38 px
/// pin), the full-size file for every context, and a redirect through our own
/// API before the CDN was reached. Opening Explore pulled roughly 15 MB and
/// could take minutes on a phone connection, starving the API calls beside it.
///
/// So each caller now states the [size] it is actually painting, and this
/// picks the matching stored variant, caps the decode, caches to disk, and —
/// for the larger sizes — paints the thumbnail first so something appears
/// almost immediately and sharpens in place.
class PlaceImage extends StatelessWidget {
  const PlaceImage({
    super.key,
    required this.path,
    required this.size,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.decodeWidth,
    this.errorBuilder,
    this.placeholderOverlay,
  });

  /// The stored value (`/uploads/…`, or an absolute provider URL).
  final dynamic path;

  /// What this is being painted at — drives the variant and the decode cap.
  final ImageVariant size;

  final double? width;
  final double? height;
  final BoxFit fit;
  final BorderRadius? borderRadius;

  /// Caps the decode of a [ImageVariant.full] photo at this many pixels
  /// wide. The full viewer decodes at the screen's width: uncapped, a few
  /// pages of it side by side were enough to make a low-memory phone stutter.
  /// The disk still keeps the whole file. A thumbnail takes it too, for a
  /// box far smaller than its 320, such as a map pin.
  final int? decodeWidth;

  /// What a photo that fails to load shows instead of the small grey tile.
  final WidgetBuilder? errorBuilder;

  /// Drawn over the preview while the photo itself is still on its way, and
  /// gone once it has arrived.
  final Widget? placeholderOverlay;

  /// Decode caps, a little above the largest box each variant is used in, so
  /// a resize never looks soft. Memory, not bandwidth: bandwidth is the
  /// variant's job.
  int? get _decodeWidth => switch (size) {
        ImageVariant.thumb => decodeWidth ?? 320,
        ImageVariant.medium => 800,
        ImageVariant.full => decodeWidth,
      };

  /// The disk cap follows the variant, never [decodeWidth]: the full file is
  /// the one copy worth keeping whole.
  int? get _diskWidth => switch (size) {
        ImageVariant.thumb => 320,
        ImageVariant.medium => 800,
        ImageVariant.full => null,
      };

  @override
  Widget build(BuildContext context) {
    final url = ApiConfig.mediaUrl(path, variant: size);
    if (url == null) return _fallback();

    // An absolute URL (provider avatar, picsum fallback) has no variants, so
    // there is no smaller version to preview first.
    final preview = size == ImageVariant.thumb
        ? null
        : ApiConfig.mediaUrl(path, variant: ImageVariant.thumb);
    final hasPreview = preview != null && preview != url;

    Widget image = CachedNetworkImage(
      imageUrl: url,
      width: width,
      height: height,
      fit: fit,
      memCacheWidth: _decodeWidth,
      maxWidthDiskCache: _diskWidth,
      fadeInDuration: GoYoMotion.quick,
      // The default held the soft preview for a full second after the
      // sharp photo was ready.
      fadeOutDuration: GoYoMotion.quick,
      // The thumbnail is ~35x smaller, so it lands almost at once and gives
      // the eye something real instead of an empty grey box.
      placeholder: hasPreview
          ? (context, _) => _withOverlay(CachedNetworkImage(
                imageUrl: preview,
                width: width,
                height: height,
                fit: fit,
                // A thumb's own caps, so this is the disk entry a list's
                // thumb already filled, not a second download of it.
                memCacheWidth: 320,
                maxWidthDiskCache: 320,
                fadeOutDuration: GoYoMotion.quick,
                placeholder: (context, _) => _loading(),
                errorWidget: (context, _, _) => _loading(),
              ))
          : (context, _) => _withOverlay(_loading()),
      errorWidget: (context, _, _) => _failed(context),
    );

    if (borderRadius != null) {
      image = ClipRRect(borderRadius: borderRadius!, child: image);
    }
    return image;
  }

  Widget _withOverlay(Widget preview) => placeholderOverlay == null
      ? preview
      : Stack(fit: StackFit.passthrough, children: [preview, placeholderOverlay!]);

  /// A missing variant is not a missing photo: a GIF is stored as its
  /// original only, with no `_th` or `_md` beside it. So a smaller size that
  /// fails asks for the original, decoded at the same cap, before giving up.
  Widget _failed(BuildContext context) {
    final original = ApiConfig.mediaUrl(path, variant: ImageVariant.full);
    final asked = ApiConfig.mediaUrl(path, variant: size);
    if (size != ImageVariant.full && original != null && original != asked) {
      return CachedNetworkImage(
        imageUrl: original,
        width: width,
        height: height,
        fit: fit,
        memCacheWidth: _decodeWidth,
        maxWidthDiskCache: _diskWidth,
        fadeInDuration: GoYoMotion.quick,
        fadeOutDuration: GoYoMotion.quick,
        placeholder: (context, _) => _loading(),
        errorWidget: (context, _, _) =>
            errorBuilder?.call(context) ?? _fallback(),
      );
    }
    return errorBuilder?.call(context) ?? _fallback();
  }

  Widget _loading() => Container(
        width: width,
        height: height,
        color: GoYo.line.withValues(alpha: 0.35),
      );

  Widget _fallback() => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: GoYo.line.withValues(alpha: 0.35),
          borderRadius: borderRadius,
        ),
        child: Icon(Icons.image_not_supported_rounded,
            size: GoYoIconSize.small, color: GoYo.textMuted),
      );
}
