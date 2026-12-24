/// How a shared trip looks in a chat.
library;

import 'package:flutter/material.dart';

import '../api_config.dart';
import '../app_theme.dart';
import '../widgets/place_image.dart';
import '../widgets/soft.dart';
import 'shared_trip.dart';

/// The picture, the name, where and when, and the way in. On a surface of its
/// own, so that it reads the same in the sender's bubble and the reader's.
class TripCard extends StatelessWidget {
  const TripCard({super.key, required this.trip, this.onOpen})
      : cover = null,
        _picture = false;

  /// To be drawn as a picture: it fills the room it is given, and [cover] is a
  /// photo that has been loaded.
  const TripCard.picture({super.key, required this.trip, this.cover})
      : onOpen = null,
        _picture = true;

  final SharedTripCard trip;

  /// Null in a preview, which has nothing to open.
  final VoidCallback? onOpen;

  final Widget? cover;
  final bool _picture;

  static const double _coverHeight = 116;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    if (!trip.shared) return const _NoLongerShared();
    final when = trip.when;
    return ConstrainedBox(
      constraints:
          BoxConstraints(maxWidth: _picture ? double.infinity : 300),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          border: Border.all(color: GoYo.line),
        ),
        child: Column(
          mainAxisSize: _picture ? MainAxisSize.max : MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_picture) Expanded(child: cover ?? const _NoCover()) else SizedBox(
              height: _coverHeight,
              child: trip.coverUrl == null
                  ? const _NoCover()
                  : ExcludeSemantics(
                      child: PlaceImage(
                        path: trip.coverUrl,
                        size: ImageVariant.medium,
                        width: double.infinity,
                        height: _coverHeight,
                        errorBuilder: (_) => _NoCover(),
                      ),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(GoYoSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(trip.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoYoType.strong),
                  if (trip.destination case final destination?) ...[
                    const SizedBox(height: GoYoSpace.xs),
                    _line(Icons.place_rounded, destination),
                  ],
                  if (when.isNotEmpty) ...[
                    const SizedBox(height: GoYoSpace.xs),
                    _line(Icons.calendar_today_rounded, when),
                  ],
                  if (onOpen != null) ...[
                    const SizedBox(height: GoYoSpace.md),
                    SoftButton.secondary(
                      label: 'View itinerary',
                      compact: true,
                      expand: true,
                      onPressed: onOpen,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _line(IconData icon, String text) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: GoYoIconSize.small, color: GoYo.accent),
          const SizedBox(width: GoYoSpace.xs + 2),
          Expanded(
            child: Text(text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoYoType.caption),
          ),
        ],
      );
}

/// Behind a trip whose first places have no photo.
class _NoCover extends StatelessWidget {
  const _NoCover();

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return ColoredBox(
      color: GoYo.surfaceInset,
      child: Center(
        child: Icon(Icons.route_rounded,
            size: GoYoIconSize.display, color: GoYo.accent),
      ),
    );
  }
}

/// Instead of the card of one that was taken back, or whose owner is gone.
class _NoLongerShared extends StatelessWidget {
  const _NoLongerShared();

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(GoYoSpace.md),
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(GoYoRadius.control),
        border: Border.all(color: GoYo.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.link_off_rounded,
              size: GoYoIconSize.small, color: GoYo.textMuted),
          const SizedBox(width: GoYoSpace.sm),
          Flexible(
            child: Text('This trip is no longer shared',
                style: GoYoType.caption),
          ),
        ],
      ),
    );
  }
}
