import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';

/// One action in an [ActionPopover].
class PopoverAction {
  final IconData icon;
  final String label;

  /// Destructive actions are the ones there is no undo for. They are coloured
  /// red and placed last, so the finger travelling to them has to pass
  /// everything safe on the way — a small deliberate cost that stops Delete
  /// being hit on the way to Reply.
  final bool destructive;
  final VoidCallback onSelected;

  const PopoverAction({
    required this.icon,
    required this.label,
    required this.onSelected,
    this.destructive = false,
  });
}

/// A floating action card, in the manner of an iOS context menu.
///
/// Replaces the Material bottom sheet the chat used to raise. The difference is
/// not decoration: a sheet arrives from the bottom of the screen with no
/// relationship to the thing it acts on, while this scales up from the item
/// that was pressed, so the connection between what you touched and what
/// appeared is never in question.
///
/// The parts that matter, and why:
///
///  * **The backdrop dims AND blurs.** Dimming alone flattens; blurring pushes
///    the conversation physically behind the card, which is what makes the
///    card read as floating rather than pasted on.
///  * **It grows from the press point.** `transform-origin` is the anchor, so
///    the card emerges from the message rather than the middle of the screen.
///  * **Leading icons, left aligned.** The eye scans one column of glyphs to
///    find the action rather than reading every label.
///  * **Springs, not curves.** A little overshoot on the way in because the
///    gesture that summoned it was a press with weight behind it. Dismissal is
///    critically damped — nothing should bounce on its way out.
///  * **It can be dismissed at any point in the animation**, including while
///    it is still arriving.
class ActionPopover {
  ActionPopover._();

  /// Show [actions] anchored to the widget at [anchorKey], or centred if the
  /// anchor is off-screen.
  static Future<void> show({
    required BuildContext context,
    required List<PopoverAction> actions,
    GlobalKey? anchorKey,
    Offset? anchorPoint,
    Widget? header,
  }) {
    HapticFeedback.mediumImpact();

    final screen = MediaQuery.of(context).size;
    Offset origin = anchorPoint ?? Offset(screen.width / 2, screen.height / 2);
    if (anchorKey?.currentContext != null) {
      final box = anchorKey!.currentContext!.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        final topLeft = box.localToGlobal(Offset.zero);
        origin = topLeft + Offset(box.size.width / 2, box.size.height / 2);
      }
    }

    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      // The scrim is painted inside the builder so it can be blurred with the
      // same animation; a plain barrierColor cannot blur.
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 260),
      pageBuilder: (ctx, _, _) => const SizedBox.shrink(),
      transitionBuilder: (ctx, anim, _, _) =>
          _PopoverLayer(anim: anim, origin: origin, actions: actions,
              header: header),
    );
  }
}

class _PopoverLayer extends StatelessWidget {
  final Animation<double> anim;
  final Offset origin;
  final List<PopoverAction> actions;
  final Widget? header;

  const _PopoverLayer({
    required this.anim,
    required this.origin,
    required this.actions,
    this.header,
  });

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Reduced motion is not "no feedback" — it is the same change delivered
    // without movement. The card cross-fades in place instead of springing.
    final calm = media.disableAnimations;

    final curved = CurvedAnimation(
      parent: anim,
      // A touch of overshoot arriving, because a press with weight behind it
      // summoned this. Nothing bounces on the way out.
      curve: calm ? Curves.easeOut : Curves.easeOutBack,
      reverseCurve: Curves.easeInCubic,
    );

    final screen = media.size;
    const cardWidth = 268.0;
    // Keep the card on screen while staying as close to the press as it can.
    final left = (origin.dx - cardWidth / 2)
        .clamp(12.0, screen.width - cardWidth - 12.0);
    final estimatedHeight = 54.0 * actions.length + (header != null ? 62 : 0);
    final wantsAbove = origin.dy > screen.height * 0.55;
    final top = wantsAbove
        ? (origin.dy - estimatedHeight - 16)
            .clamp(media.padding.top + 12, screen.height - 100.0)
        : (origin.dy + 16)
            .clamp(media.padding.top + 12,
                screen.height - estimatedHeight - 24);

    return Stack(
      children: [
        // ── Backdrop: dim and blur together ────────────────────────────────
        Positioned.fill(
          child: GestureDetector(
            onTap: () => Navigator.of(context).maybePop(),
            behavior: HitTestBehavior.opaque,
            child: AnimatedBuilder(
              animation: anim,
              builder: (_, _) => BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: 14 * anim.value,
                  sigmaY: 14 * anim.value,
                ),
                child: Container(
                  color: Colors.black
                      .withValues(alpha: 0.28 * anim.value),
                ),
              ),
            ),
          ),
        ),

        // ── The card ───────────────────────────────────────────────────────
        Positioned(
          left: left,
          top: top,
          child: AnimatedBuilder(
            animation: curved,
            builder: (_, child) => Opacity(
              opacity: anim.value.clamp(0.0, 1.0),
              child: Transform.scale(
                scale: calm ? 1.0 : 0.86 + 0.14 * curved.value,
                // Grow from the edge nearest the thing that was pressed, so
                // the card unfolds out of the message rather than the middle
                // of nowhere.
                alignment:
                    wantsAbove ? Alignment.bottomCenter : Alignment.topCenter,
                child: child,
              ),
            ),
            child: _Card(width: cardWidth, actions: actions, header: header),
          ),
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  final double width;
  final List<PopoverAction> actions;
  final Widget? header;

  const _Card({required this.width, required this.actions, this.header});

  @override
  Widget build(BuildContext context) {
    final translucent = !MediaQuery.of(context).highContrast;
    return SizedBox(
      width: width,
      child: ClipRRect(
        // 14: the middle of Apple's 12–16 range. Large enough to read as a
        // card, small enough not to eat the corner icons.
        borderRadius: BorderRadius.circular(14),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: Container(
            decoration: BoxDecoration(
              // Translucent so the conversation shows faintly through, which
              // is what keeps the card feeling like a layer above the chat
              // rather than a new screen. Solid under high contrast.
              color: GoYo.card.withValues(alpha: translucent ? 0.82 : 1.0),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                // A brighter top edge reads as light catching the material.
                color: (GoYo.dark ? Colors.white : Colors.black)
                    .withValues(alpha: 0.08),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: GoYo.dark ? 0.5 : 0.18),
                  blurRadius: 32,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (header != null) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                    child: header!,
                  ),
                  _hairline(),
                ],
                for (var i = 0; i < actions.length; i++) ...[
                  if (i > 0) _hairline(),
                  _Row(action: actions[i]),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _hairline() => Container(
        height: 0.5,
        color: (GoYo.dark ? Colors.white : Colors.black)
            .withValues(alpha: 0.09),
      );
}

/// One row. Highlights on pointer-DOWN, not on release — waiting for the tap
/// to complete before showing anything is the single thing that makes a menu
/// feel dead.
class _Row extends StatefulWidget {
  final PopoverAction action;
  const _Row({required this.action});

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final a = widget.action;
    final tint = a.destructive ? GoYo.danger : GoYo.ink;
    return Listener(
      onPointerDown: (_) => setState(() => _down = true),
      onPointerUp: (_) => setState(() => _down = false),
      onPointerCancel: (_) => setState(() => _down = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          Navigator.of(context).maybePop();
          a.onSelected();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          color: _down
              ? (GoYo.dark ? Colors.white : Colors.black)
                  .withValues(alpha: 0.07)
              : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
          child: Row(
            children: [
              // Leading icon in its own column so the glyphs line up and the
              // list can be scanned by shape rather than read word by word.
              SizedBox(
                width: 26,
                child: Icon(a.icon, size: 19, color: tint),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  a.label,
                  style: TextStyle(
                    fontSize: 15,
                    // Body-size text sits near zero tracking; only display
                    // sizes want it tightened.
                    letterSpacing: -0.1,
                    fontWeight:
                        a.destructive ? FontWeight.w600 : FontWeight.w500,
                    color: tint,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
