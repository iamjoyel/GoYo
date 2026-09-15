import 'package:flutter/material.dart';

import '../api_config.dart';
import '../app_theme.dart';

/// A traveller's profile picture in a circle, with a person-icon placeholder.
///
/// Use this instead of a bare [CircleAvatar] + [NetworkImage]: it resolves the
/// mixed-format image path via [ApiConfig.mediaUrl] (uploads are relative,
/// social sign-in avatars are absolute) and — unlike `backgroundImage` — falls
/// back to the placeholder when the image fails to load, rather than leaving an
/// empty circle.
class UserAvatar extends StatelessWidget {
  /// Stored image path: "/uploads/x.jpg" or an absolute provider URL.
  final dynamic path;
  final double radius;
  final Color? background;
  final Color? iconColor;

  const UserAvatar({
    super.key,
    required this.path,
    this.radius = 24,
    this.background,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    final url = ApiConfig.mediaUrl(path);
    final bg = background ?? GoYo.surfaceInset;
    final placeholder = Icon(
      Icons.person_rounded,
      size: radius,
      color: iconColor ?? GoYo.textMuted,
    );

    if (url == null) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: bg,
        child: placeholder,
      );
    }
    // Image.network (not backgroundImage) so errorBuilder can show the
    // placeholder when the picture 404s or the device is offline.
    return CircleAvatar(
      radius: radius,
      backgroundColor: bg,
      child: ClipOval(
        child: Image.network(
          url,
          width: radius * 2,
          height: radius * 2,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => Center(child: placeholder),
          loadingBuilder: (ctx, child, progress) => progress == null
              ? child
              : Center(
                  child: SizedBox(
                    width: radius * 0.7,
                    height: radius * 0.7,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: iconColor ?? GoYo.textMuted,
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
