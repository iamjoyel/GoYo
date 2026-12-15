/// Where the photo's owner writes their appeal.
///
/// Its own file because that is where this app keeps a popover with content
/// in it -- feedback_popover.dart, trip_notes_popover.dart,
/// weekly_hours_popover.dart and photo_check_popover.dart are all one widget
/// to one file, two of them with a single caller, so "only one screen needs
/// it" is not what decides this.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import 'soft.dart';

/// The most an appeal may carry, matching `APPEAL_MAX_CHARS`
/// (backend/main.py:21392). The field stops here for the same reason the
/// composer's does: `app_support_appeal` (backend/main.py:8104) answers 422
/// "Write up to 1000 characters." rather than trimming, so the end of a long
/// appeal would be lost to it.
const int kAppealMaxChars = 1000;

/// Where the owner writes their appeal.
///
/// A popover out of the Appeal row, never a sheet, which is the house rule --
/// and built here the way trip_notes_popover.dart and feedback_popover.dart
/// build theirs, because they are the two halves this needs: the card growing
/// out of the control that summoned it, and a field inside it. It is private
/// to this page rather than a seventh widget in lib/widgets, since nothing
/// else has an appeal to write.
///
/// Completes with the words written, trimmed, or null when the card was
/// closed without sending. Trimmed because the server strips before judging
/// (`sanitize_text(...).strip()`, backend/main.py:8103), so trailing spaces
/// are not the traveller's text and must not be what fills the 1000.
class AppealPopover {
  AppealPopover._();

  static Future<String?> show({
    required BuildContext context,
    required GlobalKey anchorKey,
  }) {
    HapticFeedback.mediumImpact();
    final screen = MediaQuery.sizeOf(context);
    var origin = Offset(screen.width / 2, screen.height / 3);
    final box = anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      origin = box.localToGlobal(Offset.zero) +
          Offset(box.size.width / 2, box.size.height / 2);
    }
    return showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      // Painted in the builder so the scrim blurs on the same animation; a
      // plain barrierColor cannot blur.
      barrierColor: Colors.transparent,
      transitionDuration: GoYoMotion.quick,
      pageBuilder: (ctx, _, _) => const SizedBox.shrink(),
      transitionBuilder: (ctx, anim, _, _) =>
          _AppealLayer(anim: anim, origin: origin),
    );
  }
}

/// The room the card asks for: a title, a line of guidance, a five-line field
/// and the button it ends in.
///
/// It is what the card is NEVER squeezed below. Where there is less than this
/// under the Appeal row -- most of the way down a short screen, or any screen
/// with the keyboard up -- the card is lifted up the page instead of being
/// shortened, because a shortened card is one whose Send has scrolled out of
/// sight inside it. Only where the whole screen holds less does it give way
/// and scroll inside itself.
const double _appealCardRoom = 380;

class _AppealLayer extends StatelessWidget {
  const _AppealLayer({required this.anim, required this.origin});

  final Animation<double> anim;
  final Offset origin;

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
    final double left = (origin.dx - cardWidth / 2)
        .clamp(12.0, math.max(12.0, screen.width - cardWidth - 12.0))
        .toDouble();
    // The room the keyboard leaves, or the room above the system bar when
    // there is none.
    final floor = media.padding.top + 12;
    final ceiling = screen.height -
        math.max(media.viewInsets.bottom, media.padding.bottom) -
        12;
    final room = math.min(_appealCardRoom, ceiling - floor);
    final double top = (origin.dy + 16)
        .clamp(floor, math.max(floor, ceiling - room))
        .toDouble();
    final draft = GlobalKey<_AppealCardState>();

    return Material(
      // Without a Material ancestor every Text renders with Flutter's debug
      // double underline, and the TextField will not build at all.
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              // While there is a draft the scrim only puts the keyboard away:
              // a stray tap beside the card must not throw away an appeal
              // somebody has just written. The same choice
              // feedback_popover.dart makes, for the same reason.
              onTap: () {
                if (draft.currentState?.holdsDraft ?? false) {
                  FocusManager.instance.primaryFocus?.unfocus();
                } else {
                  Navigator.of(context).maybePop();
                }
              },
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
                child: _AppealCard(
                  key: draft,
                  width: cardWidth,
                  maxHeight: math.max(ceiling - top, room),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AppealCard extends StatefulWidget {
  const _AppealCard({
    super.key,
    required this.width,
    required this.maxHeight,
  });

  final double width;
  final double maxHeight;

  @override
  State<_AppealCard> createState() => _AppealCardState();
}

class _AppealCardState extends State<_AppealCard> {
  final _text = TextEditingController();

  /// Whether there is anything in here worth protecting from a stray tap.
  bool get holdsDraft => _text.text.trim().isNotEmpty;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final translucent = !MediaQuery.of(context).highContrast;
    return SizedBox(
      width: widget.width,
      child: DecoratedBox(
        // Outside the clip, where a shadow can be seen.
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          boxShadow: GoYo.floatShadow,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              constraints: BoxConstraints(maxHeight: widget.maxHeight),
              decoration: BoxDecoration(
                color: GoYo.floatSurface
                    .withValues(alpha: translucent ? 0.9 : 1.0),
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
                            'Appeal this',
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
                  Container(
                    height: 0.5,
                    color: (GoYo.dark ? Colors.white : Colors.black)
                        .withValues(alpha: 0.09),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(GoYoSpace.lg),
                      child: _form(),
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

  Widget _form() {
    // Trimmed, exactly as the server trims before judging whether anything
    // was written (backend/main.py:8103). An appeal of nothing but spaces has
    // to read as empty here too, or Send lights up and earns that 422.
    final empty = !holdsDraft;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Support will read this and reply in this conversation.',
          style: GoYoType.caption,
        ),
        const SizedBox(height: GoYoSpace.md),
        SoftField(
          controller: _text,
          hint: 'Why should we look at this again?',
          // The field's own counter is the live count, so the number shown
          // and the number enforced are one thing -- the same reasoning the
          // composer's cap carries above.
          maxLength: kAppealMaxChars,
          maxLines: 5,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
        ),
        if (empty) ...[
          const SizedBox(height: GoYoSpace.xs),
          // Why the button is grey, in their terms: a dead control with
          // nothing beside it is the dead end [_note] exists to prevent.
          Text('Write your appeal to send it.', style: GoYoType.caption),
        ],
        const SizedBox(height: GoYoSpace.lg),
        SoftButton.primary(
          label: 'Send appeal',
          expand: true,
          onPressed:
              empty ? null : () => Navigator.of(context).pop(_text.text.trim()),
        ),
      ],
    );
  }
}
