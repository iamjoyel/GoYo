import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';

/// One group of notes about a built trip -- the repairs, the must-sees that
/// would not fit, what the destination could not fill, a day's own warnings.
class TripNote {
  final IconData icon;
  final Color tint;
  final String title;
  final List<String> lines;

  const TripNote({
    required this.icon,
    required this.tint,
    required this.title,
    required this.lines,
  });
}

/// The trip's notes, on demand.
///
/// These used to be four stacked cards between the summary and the timeline,
/// two of them amber with warning triangles. On a plan that had anything to
/// say they pushed the trip itself off the first screen and made an ordinary
/// outcome -- "there are more places here than fit in three days" -- look like
/// something had gone wrong. They are the same words; the difference is that
/// the traveller now asks for them.
///
/// Presented the way [ActionPopover] presents a menu, because that is the
/// house pattern: blurred scrim, translucent card scaling out of the control
/// that opened it, and dismissed by the scrim, the button, or Back.
class TripNotesPopover {
  TripNotesPopover._();

  static Future<void> show({
    required BuildContext context,
    required List<TripNote> notes,
    GlobalKey? anchorKey,
    String title = 'About this trip',
  }) async {
    if (notes.isEmpty) return;
    HapticFeedback.mediumImpact();

    final screen = MediaQuery.of(context).size;
    Offset origin = Offset(screen.width / 2, screen.height / 3);
    final box = anchorKey?.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      origin = box.localToGlobal(Offset.zero) +
          Offset(box.size.width / 2, box.size.height / 2);
    }

    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      // Painted in the builder so the scrim blurs on the same animation; a
      // plain barrierColor cannot blur.
      barrierColor: Colors.transparent,
      transitionDuration: GoYoMotion.quick,
      pageBuilder: (ctx, _, _) => const SizedBox.shrink(),
      transitionBuilder: (ctx, anim, _, _) =>
          _NotesLayer(anim: anim, origin: origin, notes: notes, title: title),
    );
  }
}

class _NotesLayer extends StatelessWidget {
  final Animation<double> anim;
  final Offset origin;
  final List<TripNote> notes;
  final String title;

  const _NotesLayer({
    required this.anim,
    required this.origin,
    required this.notes,
    required this.title,
  });

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Reduced motion is not "no feedback" -- it is the same change delivered
    // without movement.
    final calm = media.disableAnimations;
    final curved = CurvedAnimation(
      parent: anim,
      curve: calm ? Curves.easeOut : Curves.easeOutBack,
      reverseCurve: Curves.easeInCubic,
    );

    final screen = media.size;
    final cardWidth = (screen.width - 40).clamp(260.0, 380.0);
    final left =
        (origin.dx - cardWidth / 2).clamp(12.0, screen.width - cardWidth - 12.0);
    // Never taller than the screen it sits on: the card scrolls inside itself
    // rather than running off the bottom on a plan with a lot to say.
    final maxHeight = screen.height - media.padding.top - media.padding.bottom - 96;
    final top = (origin.dy + 16).clamp(
      media.padding.top + 12,
      (screen.height - 160).clamp(media.padding.top + 12, double.infinity),
    );

    return Material(
      // Without a Material ancestor every Text renders with Flutter's debug
      // double underline.
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: () => Navigator.of(context).maybePop(),
              behavior: HitTestBehavior.opaque,
              child: AnimatedBuilder(
                animation: anim,
                builder: (_, _) => BackdropFilter(
                  filter: ImageFilter.blur(
                    sigmaX: 18 * anim.value,
                    sigmaY: 18 * anim.value,
                  ),
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.28 * anim.value),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            child: FadeTransition(
              opacity: anim,
              child: ScaleTransition(
                scale: calm ? const AlwaysStoppedAnimation(1.0) : curved,
                // Grows out of the control that summoned it, not out of its
                // own middle.
                alignment: Alignment(
                  ((origin.dx - left) / cardWidth * 2 - 1).clamp(-1.0, 1.0),
                  -1.0,
                ),
                child: _Card(
                  width: cardWidth,
                  maxHeight: maxHeight,
                  notes: notes,
                  title: title,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final double width;
  final double maxHeight;
  final List<TripNote> notes;
  final String title;

  const _Card({
    required this.width,
    required this.maxHeight,
    required this.notes,
    required this.title,
  });

  @override
  Widget build(BuildContext context) {
    final translucent = !MediaQuery.of(context).highContrast;
    return SizedBox(
      width: width,
      child: DecoratedBox(
        // Outside the clip, where a shadow can be seen; the old glassShadow
        // sat inside the ClipRRect and was cut away.
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          boxShadow: GoYo.floatShadow,
        ),
        child: ClipRRect(
        borderRadius: BorderRadius.circular(GoYoRadius.control),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: Container(
            constraints: BoxConstraints(maxHeight: maxHeight),
            decoration: BoxDecoration(
              color:
                  GoYo.floatSurface.withValues(alpha: translucent ? 0.9 : 1.0),
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: Border.all(
                // A brighter top edge reads as light catching the material.
                color: (GoYo.dark ? Colors.white : Colors.black)
                    .withValues(alpha: 0.08),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: GoYoType.strong.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded,
                            size: GoYoIconSize.regular),
                        color: GoYo.textMuted,
                        tooltip: 'Close',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                ),
                _hairline(),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < notes.length; i++) ...[
                          if (i > 0) _hairline(),
                          _Section(note: notes[i]),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }

  Widget _hairline() => Container(
        height: 0.5,
        color:
            (GoYo.dark ? Colors.white : Colors.black).withValues(alpha: 0.09),
      );
}

class _Section extends StatelessWidget {
  final TripNote note;

  const _Section({required this.note});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(note.icon, size: GoYoIconSize.small, color: note.tint),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  note.title,
                  style: GoYoType.strongSmall,
                ),
              ),
            ],
          ),
          for (final line in note.lines)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                line,
                style: GoYoType.caption.copyWith(height: 1.35),
              ),
            ),
        ],
      ),
    );
  }
}
