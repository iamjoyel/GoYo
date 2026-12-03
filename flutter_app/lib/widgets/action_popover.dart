import 'dart:math' as math;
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

  /// Drawn in place of [icon] when given, at the glyph's size. The maps
  /// chooser shows each app's own icon here: a row of identical glyphs
  /// would leave Waze and Google Maps to be told apart by reading.
  final Widget? leading;

  const PopoverAction({
    required this.icon,
    required this.label,
    required this.onSelected,
    this.destructive = false,
    this.leading,
  });
}

/// A floating action card, in the manner of an iOS context menu.
///
/// Three layers, and the middle one is the point:
///
///  1. **The screen behind**, blurred and dimmed — pushed back so it reads as
///     a different plane rather than the same surface with a tint over it.
///  2. **The item that was pressed**, lifted out of that blur and left in
///     perfect focus at the exact place it already occupied. Keeping it where
///     it sits is what preserves the sense of place; redrawing it in the
///     middle of the screen would leave the person hunting for which message
///     they actually pressed.
///  3. **The card**, growing out of the lifted item.
///
/// The lifted copy is live, not a screenshot, so its text can be selected —
/// which is how part of a message gets copied rather than all of it.
class ActionPopover {
  ActionPopover._();

  /// Show [actions]. Completes once the card has fully closed and the chosen
  /// action has run.
  ///
  /// [liftedRect] and [liftedChild] describe the item to raise out of the
  /// blur. Without them the card simply appears at [anchorPoint].
  static Future<void> show({
    required BuildContext context,
    required List<PopoverAction> actions,
    Rect? liftedRect,
    Widget? liftedChild,
    GlobalKey? anchorKey,
    Offset? anchorPoint,
    Widget? header,
  }) async {
    HapticFeedback.mediumImpact();

    final screen = MediaQuery.of(context).size;
    Offset origin = anchorPoint ?? Offset(screen.width / 2, screen.height / 2);
    if (liftedRect != null) {
      origin = liftedRect.center;
    } else if (anchorKey?.currentContext != null) {
      final box = anchorKey!.currentContext!.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        origin = box.localToGlobal(Offset.zero) +
            Offset(box.size.width / 2, box.size.height / 2);
      }
    }

    // The chosen action runs AFTER the route is gone, not alongside it.
    // Running it inside the tap meant an action that opens a dialog raced the
    // closing animation, and the card was still on screen underneath —
    // reported as the menu not closing after Delete.
    VoidCallback? chosen;

    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      // Painted in the builder instead, so the scrim can blur with the same
      // animation; a plain barrierColor cannot blur.
      barrierColor: Colors.transparent,
      transitionDuration: GoYoMotion.quick,
      pageBuilder: (ctx, _, _) => const SizedBox.shrink(),
      transitionBuilder: (ctx, anim, _, _) => _PopoverLayer(
        anim: anim,
        origin: origin,
        actions: actions,
        header: header,
        liftedRect: liftedRect,
        liftedChild: liftedChild,
        onChoose: (run) => chosen = run,
      ),
    );

    chosen?.call();
  }
}

class _PopoverLayer extends StatelessWidget {
  final Animation<double> anim;
  final Offset origin;
  final List<PopoverAction> actions;
  final Widget? header;
  final Rect? liftedRect;
  final Widget? liftedChild;
  final ValueChanged<VoidCallback> onChoose;

  const _PopoverLayer({
    required this.anim,
    required this.origin,
    required this.actions,
    required this.onChoose,
    this.header,
    this.liftedRect,
    this.liftedChild,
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
    final left = (origin.dx - cardWidth / 2)
        .clamp(12.0, screen.width - cardWidth - 12.0);

    // Sit the card clear of the lifted message rather than over it — the
    // whole point of lifting it is that it stays readable.
    final estimatedHeight = 54.0 * actions.length + (header != null ? 74 : 0);
    final lift = liftedRect;
    final below = lift != null ? lift.bottom + 12 : origin.dy + 16;
    final above = lift != null
        ? lift.top - estimatedHeight - 12
        : origin.dy - estimatedHeight - 16;
    final fitsBelow = below + estimatedHeight < screen.height - 24;
    final placeAbove = !fitsBelow;
    final highest = media.padding.top + 12;
    final top = (placeAbove ? above : below)
        .clamp(highest,
            (screen.height - estimatedHeight - 24)
                .clamp(media.padding.top + 12, double.infinity));

    return Material(
      // Without a Material ancestor every Text in here renders with Flutter's
      // debug double underline. That is what the underline under each menu
      // label was — not styling, a missing ancestor.
      type: MaterialType.transparency,
      child: Stack(
        children: [
          // ── 1. The screen behind: blurred and dimmed ───────────────────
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
                    color: Colors.black.withValues(alpha: 0.3 * anim.value),
                  ),
                ),
              ),
            ),
          ),

          // ── 2. The pressed message, lifted clear of the blur ───────────
          if (lift != null && liftedChild != null)
            Positioned(
              // Full row width with the child aligning itself, exactly as it
              // does in the conversation. Pinning the width to the measured
              // rect re-laid the bubble under tighter constraints and wrapped
              // a one-line message onto two, which broke the illusion that
              // this is the same object standing where it already was.
              left: 0,
              right: 0,
              top: lift.top,
              child: AnimatedBuilder(
                animation: curved,
                builder: (_, child) => Transform.scale(
                  // Barely more than its own size. A big jump would break the
                  // sense that this is the same object, still in place.
                  scale: calm ? 1.0 : 1 + 0.03 * curved.value.clamp(0.0, 1.0),
                  child: child,
                ),
                child: liftedChild,
              ),
            ),

          // ── 3. The card ────────────────────────────────────────────────
          Positioned(
            left: left,
            top: top,
            child: AnimatedBuilder(
              animation: curved,
              builder: (_, child) => Opacity(
                opacity: anim.value.clamp(0.0, 1.0),
                child: Transform.scale(
                  scale: calm ? 1.0 : 0.86 + 0.14 * curved.value,
                  // Unfolds out of the edge nearest the message it belongs to.
                  alignment:
                      placeAbove ? Alignment.bottomCenter : Alignment.topCenter,
                  child: child,
                ),
              ),
              child: _Card(
                width: cardWidth,
                // A card that cannot move any higher and still does not fit (a
                // long list, a phone held sideways) scrolls instead of running
                // off where nothing can reach it. One with room to spare above
                // it is only kept on the screen: opened low down, a short menu
                // must not be squeezed into the strip below its anchor.
                maxHeight: top <= highest
                    ? screen.height - top - media.padding.bottom - 12
                    : math.max(screen.height - top, estimatedHeight + 60),
                actions: actions,
                header: header,
                onChoose: onChoose,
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
  final List<PopoverAction> actions;
  final Widget? header;
  final ValueChanged<VoidCallback> onChoose;

  const _Card({
    required this.width,
    required this.maxHeight,
    required this.actions,
    required this.onChoose,
    this.header,
  });

  @override
  Widget build(BuildContext context) {
    final translucent = !MediaQuery.of(context).highContrast;
    return SizedBox(
      width: width,
      child: DecoratedBox(
        // The floating shadow sits OUTSIDE the clip. It used to be drawn on
        // the container inside the ClipRRect, where it was cut away with
        // everything else and the card never had any lift at all.
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          boxShadow: GoYo.floatShadow,
        ),
        child: ClipRRect(
        borderRadius: BorderRadius.circular(GoYoRadius.control),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: Container(
            decoration: BoxDecoration(
              // Translucent, so the conversation shows faintly through and the
              // card reads as a layer above the chat rather than a new screen.
              color: GoYo.floatSurface.withValues(alpha: translucent ? 0.9 : 1.0),
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: Border.all(
                // A brighter top edge reads as light catching the material.
                color: (GoYo.dark ? Colors.white : Colors.black)
                    .withValues(alpha: 0.08),
              ),
            ),
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SingleChildScrollView(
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
                  _Row(action: actions[i], onChoose: onChoose),
                ],
              ],
              ),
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

/// One row. Highlights on pointer-DOWN, not on release — waiting for the tap
/// to complete before showing anything is the single thing that makes a menu
/// feel dead.
class _Row extends StatefulWidget {
  final PopoverAction action;
  final ValueChanged<VoidCallback> onChoose;
  const _Row({required this.action, required this.onChoose});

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
          HapticFeedback.selectionClick();
          // Hand the action back and close. It runs once the route is gone.
          widget.onChoose(a.onSelected);
          Navigator.of(context).maybePop();
        },
        child: AnimatedContainer(
          duration: GoYoMotion.press,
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
                  child: a.leading != null
                      // Centred in the column, as the glyph is.
                      ? Center(
                          child: SizedBox.square(
                              dimension: GoYoIconSize.regular,
                              child: a.leading),
                        )
                      : Icon(a.icon, size: GoYoIconSize.regular, color: tint)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  a.label,
                  style: TextStyle(
                    fontSize: 15, // ignore: type-scale -- body size, without body's leading, so rows keep their height
                    letterSpacing: -0.1,
                    // Stated explicitly rather than inherited: this text sits
                    // in a dialog route, and an inherited decoration is how
                    // the underline got here in the first place.
                    decoration: TextDecoration.none,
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
