import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../api_config.dart';
import '../app_theme.dart';
import '../services/people_cache.dart';

/// The one way a photo of a person reaches the screen: PlaceImage's twin.
///
/// Connect cards, the profile hero, the liked-you row and the setup slots
/// all called `Image.network` on the full original, some on a hand-built
/// `'${ApiConfig.baseUrl}$path'` that went through our own API for a 302
/// before the CDN. Nothing was kept on disk, so every launch downloaded every
/// face again, up to 1600 px each.
///
/// So the caller states the [size] it paints. This asks the CDN for that
/// stored variant, caps the decode, keeps it in the people store, and for
/// the larger sizes paints the next size down first. Unlike a place photo, a
/// person's upload may have no variants at all (one from before they
/// existed, or a GIF), so a variant that fails falls back to the full
/// original before giving up.
class PeopleImage extends StatelessWidget {
  const PeopleImage({
    super.key,
    required this.path,
    required this.size,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.placeholder,
    this.failed,
    this.decodeWidth,
  });

  /// The stored value: `/uploads/…`, either absolute form of our own, or a
  /// provider URL (a Google avatar).
  final dynamic path;

  /// What this is painted at: drives the variant, the decode cap and the
  /// preview.
  final ImageVariant size;

  final double? width;
  final double? height;
  final BoxFit fit;
  final BorderRadius? borderRadius;

  /// Shown while loading, on failure, and with no path. A plain inset box
  /// when not given.
  final Widget? placeholder;

  /// Shown instead of [placeholder] once every copy has failed: the profile
  /// hero collapses rather than leave an empty block.
  final Widget? failed;

  /// Overrides the in-memory decode width, for a caller that knows its box
  /// is smaller than the variant (an avatar: its diameter at the device's
  /// pixel ratio). The disk copy stays the variant's own: capped at this
  /// too, every avatar size kept another resized copy of the same face.
  final int? decodeWidth;

  static int? _capFor(ImageVariant v) => switch (v) {
        ImageVariant.thumb => 320,
        ImageVariant.medium => 800,
        ImageVariant.full => null,
      };

  @override
  Widget build(BuildContext context) {
    // Canonical first: mediaUrl hands an absolute URL back untouched, so an
    // own-host one asked for as a thumb was the full original.
    final canonical = ApiConfig.mediaPath(path is String ? path : null);
    final url = ApiConfig.mediaUrl(canonical, variant: size);
    if (url == null) return _held();
    final full = ApiConfig.mediaUrl(canonical);
    final cap = _capFor(size);

    final previewSize = switch (size) {
      ImageVariant.thumb => null,
      ImageVariant.medium => ImageVariant.thumb,
      ImageVariant.full => ImageVariant.medium,
    };
    final preview = previewSize == null
        ? null
        : ApiConfig.mediaUrl(canonical, variant: previewSize);

    Widget image = _cached(
      url,
      cap,
      // The smaller copy lands almost at once (and is often on disk
      // already, from a list or the deck), so the face is there while the
      // sharp one loads. A provider URL has no smaller copy.
      placeholder: preview != null && preview != url
          ? (_, _) => _cached(preview, _capFor(previewSize!),
              placeholder: (_, _) => _held(), error: (_, _, _) => _held())
          : (_, _) => _held(),
      error: (_, _, _) => full != null && full != url
          ? _cached(full, cap,
              placeholder: (_, _) => _held(), error: (_, _, _) => _gone())
          : _gone(),
    );
    if (borderRadius != null) {
      image = ClipRRect(borderRadius: borderRadius!, child: image);
    }
    return image;
  }

  Widget _cached(
    String url,
    int? cap, {
    required PlaceholderWidgetBuilder placeholder,
    required LoadingErrorWidgetBuilder error,
  }) =>
      CachedNetworkImage(
        imageUrl: url,
        cacheManager: PeopleCache.manager,
        width: width,
        height: height,
        fit: fit,
        // Memory at the box's own size; disk at the variant's, one entry per
        // URL however many sizes it is shown at.
        memCacheWidth: decodeWidth != null && (cap == null || decodeWidth! < cap)
            ? decodeWidth
            : cap,
        maxWidthDiskCache: cap,
        fadeInDuration: GoYoMotion.quick,
        // The default holds the preview for a full second after the sharp
        // copy is ready.
        fadeOutDuration: GoYoMotion.quick,
        placeholder: placeholder,
        errorWidget: error,
      );

  Widget _held() =>
      placeholder ??
      Container(
        width: width,
        height: height,
        color: GoYo.surfaceInset,
      );

  Widget _gone() => failed ?? _held();
}
