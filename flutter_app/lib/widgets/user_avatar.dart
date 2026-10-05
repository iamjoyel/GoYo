import 'package:flutter/material.dart';

import '../api_config.dart';
import '../app_theme.dart';
import 'people_image.dart';

/// A traveller's profile picture in a circle, with a person-icon placeholder.
///
/// Use this instead of a bare [CircleAvatar] + [NetworkImage]: it resolves the
/// mixed-format image path (uploads are relative, social sign-in avatars are
/// absolute) and — unlike `backgroundImage` — falls back to the placeholder
/// when the image fails to load, rather than leaving an empty circle.
///
/// Through [PeopleImage]: it used `Image.network` on the full original, so a
/// 48 px chat-row face decoded a picture up to 1600 px wide and was
/// downloaded again on every launch. It now asks for the variant its size
/// needs, decodes at its own diameter, and keeps the copy on disk.
class UserAvatar extends StatelessWidget {
  /// Stored image path: "/uploads/x.jpg" or an absolute provider URL.
  final dynamic path;
  final double radius;
  final Color? background;
  final Color? iconColor;

  /// Shown with no picture, while it loads and if it fails. The person icon
  /// when not given; Connect search keeps its initial letter.
  final Widget? placeholder;

  const UserAvatar({
    super.key,
    required this.path,
    this.radius = 24,
    this.background,
    this.iconColor,
    this.placeholder,
  });

  /// Above this the thumb (~320 px) would look soft.
  static const _thumbMaxRadius = 60.0;

  @override
  Widget build(BuildContext context) {
    final bg = background ?? GoYo.surfaceInset;
    final held = Center(
      child: placeholder ??
          Icon(
            Icons.person_rounded,
            size: radius,
            color: iconColor ?? GoYo.textMuted,
          ),
    );
    final variant = radius <= _thumbMaxRadius
        ? ImageVariant.thumb
        : ImageVariant.medium;
    // The circle's own pixels, never more than the variant holds.
    final diameter =
        (radius * 2 * MediaQuery.devicePixelRatioOf(context)).ceil();
    final cap = variant == ImageVariant.thumb ? 320 : 800;

    return CircleAvatar(
      radius: radius,
      backgroundColor: bg,
      child: ClipOval(
        // The placeholder while it loads, not a spinner: a spinner in every
        // chat row read as the app labouring over each face.
        child: PeopleImage(
          path: path,
          size: variant,
          width: radius * 2,
          height: radius * 2,
          decodeWidth: diameter < cap ? diameter : cap,
          placeholder: held,
        ),
      ),
    );
  }
}
