import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Soft depth — the shared surfaces and controls
// ═══════════════════════════════════════════════════════════════════════════
//
// "Soft depth, clear usability." Built to the apple-design standard, and to
// four rules that are easy to break one call site at a time:
//
// 1. Depth builds hierarchy; it is never the only signal. A selected chip
//    also carries an accent ring, an accent label and `Semantics.selected`
//    (the Explore map row follows its own reference: pressed in, ink label,
//    still `Semantics.selected`); a field carries a real edge. Neumorphic shadows sit far below the 3:1 a
//    boundary needs, so they cannot be what tells a traveller a state exists.
// 2. The main action is FILLED. A same-colour bump is a secondary action.
// 3. Colours are read at build and paint time, never tweened or cached in
//    State: the palette is static getters, and a theme flip restyles only what
//    rebuilds. Every widget here also depends on `Theme.of(context)`, so even a
//    `const` instance rebuilds when MaterialApp's theme changes.
// 4. Nothing loops. Loading is a static skeleton, because a repeating
//    animation would hang every `pumpAndSettle` in the widget tests — and a
//    pulsing placeholder is noise to a traveller waiting on a slow network.
//
// Before this file the app had no shared button, card, chip or field: eleven
// chip recipes, six field styles and 118 tap targets with no press feedback.

// ── Painting ───────────────────────────────────────────────────────────────

/// Paints an inner shadow inside [rrect]: shade on the top-left inner edge,
/// light on the bottom-right, as if the surface were pressed into the page.
///
/// Flutter's `BoxShadow` has no inset, so this draws the shape's inverse — a
/// large rect with the rounded rect punched out, offset — blurred and clipped
/// to the shape. The outer rect is inflated past the blur's reach so its own
/// edge can never bleed into the recess.
///
/// Blurred paths are a general Gaussian blur, far dearer than a `BoxShadow`,
/// so this is for fields, tracks and selected controls, not for every small
/// pill in a scrolling list — those use [_InsetEdgePainter].
void _paintInset(Canvas canvas, RRect rrect, double t) {
  if (t <= 0) return;
  final offset = GoYo.depthOffset * 0.75 * t;
  final blur = GoYo.depthBlur * 0.6;
  final sigma = Shadow.convertRadiusToSigma(blur);
  final reach = sigma * 3 + offset + 1;
  final outer = rrect.outerRect.inflate(reach);

  canvas.save();
  canvas.clipRRect(rrect);
  for (final (colour, dx) in [
    (GoYo.depthShade, offset),
    (GoYo.depthLight, -offset),
  ]) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(outer)
      ..addRRect(rrect.shift(Offset(dx, dx)));
    canvas.drawPath(
      path,
      Paint()
        ..color = colour.withValues(alpha: colour.a * t)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma),
    );
  }
  canvas.restore();
}

class _InsetPainter extends CustomPainter {
  _InsetPainter({
    required this.t,
    required this.radius,
    required this.shade,
    required this.light,
  });

  final double t;
  final double radius;
  // Colours are fields only so shouldRepaint can see a theme flip; they are
  // read from GoYo at paint time either way.
  final Color shade;
  final Color light;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius.clamp(0, size.shortestSide / 2)),
    );
    _paintInset(canvas, rrect, t);
  }

  @override
  bool shouldRepaint(_InsetPainter old) =>
      old.t != t ||
      old.radius != radius ||
      old.shade != shade ||
      old.light != light;
}

/// The cheap recess: a 1px edge that runs from shade (top left) to light
/// (bottom right). No blur, so it can sit on every pill in a long list.
class _InsetEdgePainter extends CustomPainter {
  _InsetEdgePainter({
    required this.radius,
    required this.shade,
    required this.light,
  });

  final double radius;
  final Color shade;
  final Color light;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(0.5);
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(radius.clamp(0, size.shortestSide / 2)),
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [shade, shade.withValues(alpha: 0), light],
        stops: const [0, 0.55, 1],
      ).createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(_InsetEdgePainter old) =>
      old.radius != radius || old.shade != shade || old.light != light;
}

// ── SoftGround ─────────────────────────────────────────────────────────────

/// Which surface the soft widgets below are standing on.
///
/// Neumorphism only works when a raised card is the same material as what it
/// rises from. On the page that is [GoYo.ground]; inside a sheet or a dialog
/// it is [GoYo.floatSurface], and a ground-coloured card there would read as
/// a grey slab rather than as a shape pressed out of the sheet. Holds a kind,
/// not a colour, so the colour is still read fresh on every build.
class SoftGround extends InheritedWidget {
  const SoftGround({super.key, required this.floating, required super.child});

  final bool floating;

  static Color of(BuildContext context) {
    final g = context.dependOnInheritedWidgetOfExactType<SoftGround>();
    return (g?.floating ?? false) ? GoYo.floatSurface : GoYo.ground;
  }

  @override
  bool updateShouldNotify(SoftGround old) => old.floating != floating;
}

// ── SoftSurface ────────────────────────────────────────────────────────────

/// A surface pressed out of, or into, the page.
///
/// [depth] picks the tier; [pressed] and [selected] move it the way every soft
/// control moves: a press sinks a raised surface most of the way to flat, a
/// selection sinks it into a recess and adds a ring. Only depth and scale are
/// animated — from wherever they currently are, so a press interrupted by a
/// release simply turns around.
///
/// Keep this OUTSIDE any `ClipRRect`: its shadows fall beyond its bounds.
/// [clipChild] clips the content to the shape instead, for images.
class SoftSurface extends StatelessWidget {
  const SoftSurface({
    super.key,
    this.depth = GoYoDepth.raised,
    this.radius = GoYoRadius.card,
    this.padding,
    this.color,
    this.pressed = false,
    this.selected = false,
    this.enabled = true,
    this.edge = false,
    this.ring,
    this.ringWidth = 1.5,
    this.lite = false,
    this.clipChild = false,
    this.duration,
    this.child,
  });

  final GoYoDepth depth;
  final double radius;
  final EdgeInsetsGeometry? padding;

  /// Overrides the tier's fill — a filled call to action, a tinted notice.
  final Color? color;
  final bool pressed;
  final bool selected;

  /// A disabled surface is flat: no depth promises an action that is not there.
  final bool enabled;

  /// A [GoYo.lineStrong] edge, for controls whose boundary is the affordance.
  final bool edge;

  /// A ring in this colour (selected, focused, error). Defaults to the accent
  /// when [selected].
  final Color? ring;
  final double ringWidth;

  /// For an inset surface: the cheap 1px edge instead of a blurred recess.
  /// Use it below 48px and in anything that repeats down a list.
  final bool lite;
  final bool clipChild;
  final Duration? duration;
  final Widget? child;

  /// Depth as one number: -1 fully recessed, 0 flat, 1 fully raised.
  double get _target {
    if (!enabled) return 0;
    if (selected) return pressed ? -1 : -0.85;
    switch (depth) {
      case GoYoDepth.inset:
        return -1;
      case GoYoDepth.flat:
        return 0;
      case GoYoDepth.raised:
      case GoYoDepth.floating:
        return pressed ? 0.25 : 1;
    }
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context); // restyle on a theme flip, even when const
    final floating = depth == GoYoDepth.floating;
    final ringColour = ring ?? (selected ? GoYo.accent : null);
    final base = SoftGround.of(context);

    return TweenAnimationBuilder<double>(
      tween: Tween(end: _target),
      duration: duration ?? (pressed ? GoYoMotion.press : GoYoMotion.quick),
      curve: GoYoMotion.settleCurve,
      builder: (context, t, _) {
        final raisedT = t > 0 ? t : 0.0;
        final insetT = t < 0 ? -t : 0.0;

        final Color fill;
        if (color != null) {
          fill = color!;
        } else if (floating) {
          fill = GoYo.floatSurface;
        } else if (insetT > 0) {
          fill = Color.lerp(base, GoYo.surfaceInset, insetT)!;
        } else {
          // Dark mode's lighter face, scaled by depth so a press darkens the
          // surface back toward the ground as it sinks.
          final lift = GoYo.raisedLift;
          fill = Color.alphaBlend(lift.withValues(alpha: lift.a * raisedT), base);
        }

        final List<BoxShadow> shadows;
        if (floating) {
          shadows = raisedT == 0
              ? const []
              : [
                  for (final s in GoYo.floatShadow)
                    s.copyWith(color: s.color.withValues(alpha: s.color.a * raisedT)),
                ];
        } else {
          shadows = GoYo.raised(raisedT);
        }

        final shape = BorderRadius.circular(radius);
        Widget content = Padding(
          padding: padding ?? EdgeInsets.zero,
          child: child,
        );
        if (clipChild) {
          content = ClipRRect(borderRadius: shape, child: content);
        }

        final useLite = lite;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: fill,
            borderRadius: shape,
            boxShadow: shadows,
          ),
          position: DecorationPosition.background,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: shape,
              border: ringColour != null
                  ? Border.all(color: ringColour, width: ringWidth)
                  : edge
                      ? Border.all(color: GoYo.lineStrong)
                      : (floating
                          // The hairline that keeps a white panel from
                          // melting into a pale map tile.
                          ? Border.all(color: GoYo.line.withValues(alpha: 0.7))
                          : null),
            ),
            child: insetT == 0
                ? content
                : CustomPaint(
                    foregroundPainter: useLite
                        ? _InsetEdgePainter(
                            radius: radius,
                            shade: GoYo.depthShade,
                            light: GoYo.depthLight,
                          )
                        : _InsetPainter(
                            t: insetT,
                            radius: radius,
                            shade: GoYo.depthShade,
                            light: GoYo.depthLight,
                          ),
                    child: content,
                  ),
          ),
        );
      },
    );
  }
}

// ── SoftPressable ──────────────────────────────────────────────────────────

/// What a pressable is doing right now, handed to its builder.
@immutable
class SoftPressState {
  const SoftPressState({
    required this.pressed,
    required this.focused,
    required this.enabled,
  });
  final bool pressed;
  final bool focused;
  final bool enabled;
}

/// Tap handling for every soft control: press feedback, focus, semantics.
///
/// Built on the tap callbacks of a `GestureDetector`, not a raw `Listener`: a
/// listener is never told that a scroll won the gesture, so cards stayed sunk
/// while a list was flicked. `onTapCancel` is that message.
///
/// A fast tap delivers down and up in the same frame, which no animation can
/// show, so the pressed state is held for at least [GoYoMotion.press].
class SoftPressable extends StatefulWidget {
  const SoftPressable({
    super.key,
    required this.builder,
    this.onTap,
    this.onLongPress,
    this.semanticLabel,
    this.selected,
    this.haptic = true,
    this.scale = true,
  });

  final Widget Function(BuildContext context, SoftPressState state) builder;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticLabel;

  /// Non-null for a control that can be selected (a chip, a segment).
  final bool? selected;
  final bool haptic;

  /// Shrinks to 0.97 while pressed, unless the traveller asked for less motion.
  final bool scale;

  @override
  State<SoftPressable> createState() => _SoftPressableState();
}

class _SoftPressableState extends State<SoftPressable> {
  bool _pressed = false;
  bool _focused = false;
  DateTime? _downAt;
  Timer? _release;

  bool get _enabled => widget.onTap != null || widget.onLongPress != null;

  void _down() {
    _release?.cancel();
    _downAt = DateTime.now();
    if (!_pressed) setState(() => _pressed = true);
  }

  void _up() {
    final held = _downAt == null
        ? GoYoMotion.press
        : DateTime.now().difference(_downAt!);
    final remaining = GoYoMotion.press - held;
    _release?.cancel();
    if (remaining <= Duration.zero) {
      if (mounted && _pressed) setState(() => _pressed = false);
    } else {
      _release = Timer(remaining, () {
        if (mounted && _pressed) setState(() => _pressed = false);
      });
    }
  }

  void _tap() {
    if (widget.haptic) HapticFeedback.selectionClick();
    widget.onTap?.call();
  }

  @override
  void dispose() {
    _release?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final enabled = _enabled;
    final state = SoftPressState(
      pressed: _pressed && enabled,
      focused: _focused && enabled,
      enabled: enabled,
    );
    Widget child = widget.builder(context, state);
    if (widget.scale && !GoYoMotion.calm(context)) {
      child = AnimatedScale(
        scale: state.pressed ? 0.97 : 1,
        duration: GoYoMotion.press,
        curve: GoYoMotion.settleCurve,
        child: child,
      );
    }

    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      selected: widget.selected,
      label: widget.semanticLabel,
      // With a label given, the visible text below would merge into it and
      // TalkBack would read "Save, Save". The label is the whole announcement.
      excludeSemantics: widget.semanticLabel != null,
      onTap: widget.onTap == null ? null : _tap,
      onLongPress: widget.onLongPress,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor:
            enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              if (widget.onTap != null) _tap();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTapDown: enabled ? (_) => _down() : null,
          onTapUp: enabled ? (_) => _up() : null,
          onTapCancel: enabled ? _up : null,
          onTap: widget.onTap == null ? null : _tap,
          onLongPress: widget.onLongPress,
          child: child,
        ),
      ),
    );
  }
}

/// The 2px focus ring, drawn only while keyboard or switch focus is here.
Color? _focusRing(SoftPressState s) => s.focused ? GoYo.accent : null;

// ── Buttons ────────────────────────────────────────────────────────────────

enum _SoftButtonKind { primary, secondary, tertiary, destructive }

/// A button in one of four weights.
///
/// * [SoftButton.primary] — the one main action on a screen. Filled.
/// * [SoftButton.secondary] — a raised surface with ink text.
/// * [SoftButton.tertiary] — flat, accent text; the quiet alternative.
/// * [SoftButton.destructive] — filled in [GoYo.danger]; place it last.
///
/// [loading] keeps the button's size, swaps the label for a spinner and stops
/// taps, so a slow request cannot be sent twice and the layout does not jump.
class SoftButton extends StatelessWidget {
  const SoftButton.primary({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.loading = false,
    this.compact = false,
    this.expand = false,
  })  : _kind = _SoftButtonKind.primary,
        danger = false;

  const SoftButton.secondary({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.loading = false,
    this.compact = false,
    this.expand = false,
  })  : _kind = _SoftButtonKind.secondary,
        danger = false;

  const SoftButton.tertiary({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.loading = false,
    this.compact = false,
    this.expand = false,
    this.danger = false,
  }) : _kind = _SoftButtonKind.tertiary;

  const SoftButton.destructive({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.loading = false,
    this.compact = false,
    this.expand = false,
  })  : _kind = _SoftButtonKind.destructive,
        danger = true;

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool loading;

  /// A quiet destructive action: a tertiary button in [GoYo.danger] — the
  /// "Delete" beside "Cancel" in a dialog, where a filled red button would
  /// shout over the question being asked.
  final bool danger;

  /// 44px instead of 52, for an action inside a card.
  final bool compact;

  /// Fill the available width.
  final bool expand;
  final _SoftButtonKind _kind;

  static const double _height = 52;
  static const double _compactHeight = 44;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final enabled = onPressed != null && !loading;
    return SoftPressable(
      onTap: enabled ? onPressed : null,
      semanticLabel: loading ? '$label, loading' : label,
      builder: (context, s) {
        // A loading button is busy, not disabled: it keeps its colours.
        final looksEnabled = onPressed != null;
        final (Color? fill, Color fg, GoYoDepth depth) = switch (_kind) {
          _SoftButtonKind.primary => (
              looksEnabled ? GoYo.ctaFill : GoYo.line,
              looksEnabled ? GoYo.onCta : GoYo.textMuted,
              GoYoDepth.raised,
            ),
          _SoftButtonKind.destructive => (
              looksEnabled ? GoYo.danger : GoYo.line,
              looksEnabled ? GoYo.onDanger : GoYo.textMuted,
              GoYoDepth.raised,
            ),
          _SoftButtonKind.secondary => (
              null,
              looksEnabled ? GoYo.ink : GoYo.textMuted.withValues(alpha: 0.6),
              GoYoDepth.raised,
            ),
          _SoftButtonKind.tertiary => (
              null,
              looksEnabled
                  ? (danger ? GoYo.danger : GoYo.accent)
                  : GoYo.textMuted.withValues(alpha: 0.6),
              GoYoDepth.flat,
            ),
        };
        final filled = fill != null && looksEnabled;
        // Pressing a filled button lightens its face a touch; its shadow
        // does the sinking. A tertiary button has no face at all — it sits on
        // whatever surface holds it, a page or a sheet.
        final Color? face;
        if (_kind == _SoftButtonKind.tertiary) {
          face = s.pressed ? fg.withValues(alpha: 0.08) : Colors.transparent;
        } else if (fill == null) {
          face = null;
        } else {
          face = s.pressed ? Color.alphaBlend(fg.withValues(alpha: 0.10), fill) : fill;
        }
        final textStyle =
            (compact ? GoYoType.strongSmall : GoYoType.strong).copyWith(color: fg);
        final iconSize = compact ? GoYoIconSize.small : GoYoIconSize.regular;

        final labelRow = Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: iconSize, color: fg),
              const SizedBox(width: GoYoSpace.sm),
            ],
            Flexible(
              child: Text(
                label,
                style: textStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
            ),
          ],
        );

        final button = ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: compact ? _compactHeight : _height,
          ),
          child: SoftSurface(
            depth: depth,
            color: face,
            radius: GoYoRadius.control,
            pressed: s.pressed,
            enabled: looksEnabled && (filled || depth != GoYoDepth.flat),
            ring: _focusRing(s),
            ringWidth: 2,
            padding: EdgeInsets.symmetric(
              horizontal: compact ? GoYoSpace.lg : GoYoSpace.xl,
              vertical: GoYoSpace.sm,
            ),
            child: Center(
              widthFactor: expand ? null : 1,
              heightFactor: 1,
              child: loading
                  ? Stack(
                      alignment: Alignment.center,
                      children: [
                        // Invisible, so the button keeps its width.
                        Opacity(opacity: 0, child: labelRow),
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: fg,
                          ),
                        ),
                      ],
                    )
                  : labelRow,
            ),
          ),
        );
        return expand ? SizedBox(width: double.infinity, child: button) : button;
      },
    );
  }
}

/// A square or round icon control, 44px — the smallest target a thumb can
/// hit reliably.
class SoftIconButton extends StatelessWidget {
  const SoftIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.onLongPress,
    this.floating = false,
    this.filled = false,
    this.active = false,
    this.busy = false,
    this.circle = false,
    this.size = 44,
    this.iconColor,
  });

  /// The back control. Pops the route unless [onPressed] says otherwise.
  const SoftIconButton.back({
    super.key,
    this.onPressed,
    this.floating = false,
    this.tooltip = 'Back',
  })  : icon = Icons.arrow_back_rounded,
        onLongPress = null,
        filled = false,
        active = false,
        busy = false,
        circle = false,
        size = 44,
        iconColor = null;

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// A second action on hold (fit every spot, on the locate button). Name it
  /// in [tooltip]: a long press nobody is told about does not exist.
  final VoidCallback? onLongPress;

  /// Over the map or an image: the floating surface.
  final bool floating;

  /// The main action in its group (navigate), in the call-to-action fill.
  final bool filled;

  /// A toggle that is on (following your location): accent icon.
  final bool active;

  /// Working: a spinner, and no taps.
  final bool busy;
  final bool circle;
  final double size;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final tap = busy
        ? null
        : (onPressed ?? (icon == Icons.arrow_back_rounded
            ? () => Navigator.of(context).maybePop()
            : null));
    final fg = iconColor ??
        (filled
            ? GoYo.onCta
            : active
                ? GoYo.accent
                : GoYo.ink);
    return Tooltip(
      message: tooltip,
      child: SoftPressable(
        onTap: tap,
        onLongPress: busy ? null : onLongPress,
        semanticLabel: tooltip,
        builder: (context, s) => SizedBox(
          width: size,
          height: size,
          child: SoftSurface(
            depth: floating ? GoYoDepth.floating : GoYoDepth.raised,
            color: filled ? GoYo.ctaFill : null,
            radius: circle ? size / 2 : GoYoRadius.control,
            pressed: s.pressed,
            enabled: tap != null || busy,
            ring: _focusRing(s),
            ringWidth: 2,
            child: Center(
              child: busy
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: filled ? GoYo.onCta : GoYo.accent,
                      ),
                    )
                  : Icon(
                      icon,
                      size: GoYoIconSize.regular,
                      color: tap == null && !busy
                          ? GoYo.textMuted.withValues(alpha: 0.6)
                          : fg,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Chips and segments ─────────────────────────────────────────────────────

/// A filter or choice chip.
///
/// Selected sinks into a recess with an accent ring and accent label — three
/// signals, so it reads without colour vision and without depth perception.
/// On the map ([floating]) the recess cannot be seen, so the shadow drops and
/// the ring carries it.
class SoftChip extends StatelessWidget {
  const SoftChip({
    super.key,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.floating = false,
    this.illustration,
    this.icon,
    this.semanticLabel,
    this.pressedIn = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool selected;
  final bool floating;

  /// The Explore map row's style, drawn by [SoftMapPill]: semi-opaque pills
  /// with a soft shadow, and the selected one pressed down into the map. Every
  /// label stays in ink, as in the reference; `Semantics.selected` still tells
  /// a screen reader which one is chosen.
  final bool pressedIn;

  /// A category illustration, drawn at its own colours.
  final Widget? illustration;

  /// Or a glyph, tinted with the label.
  final IconData? icon;
  final String? semanticLabel;

  /// The chip's resting height at 1× text. It grows with the text scale.
  static const double height = 40;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return SoftPressable(
      onTap: onTap,
      selected: selected,
      semanticLabel: semanticLabel ?? label,
      builder: (context, s) {
        final fg = !s.enabled
            ? GoYo.textMuted.withValues(alpha: 0.6)
            : selected && !pressedIn
                ? GoYo.accent
                : GoYo.ink;
        final padding = EdgeInsets.fromLTRB(
          illustration != null || icon != null ? GoYoSpace.sm : GoYoSpace.lg,
          GoYoSpace.xs,
          GoYoSpace.lg,
          GoYoSpace.xs,
        );
        final content = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (illustration != null) ...[
              illustration!,
              const SizedBox(width: GoYoSpace.sm),
            ] else if (icon != null) ...[
              Icon(icon, size: GoYoIconSize.small, color: fg),
              const SizedBox(width: GoYoSpace.sm),
            ],
            Text(
              label,
              style: GoYoType.strongSmall.copyWith(color: fg),
              maxLines: 1,
            ),
          ],
        );
        if (pressedIn) {
          return ConstrainedBox(
            constraints: const BoxConstraints(minHeight: height),
            child: SoftMapPill(
              pressedIn: selected,
              pressed: s.pressed,
              focused: s.focused,
              enabled: s.enabled,
              padding: padding,
              child: content,
            ),
          );
        }
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: height),
          child: SoftSurface(
            depth: floating ? GoYoDepth.floating : GoYoDepth.raised,
            radius: GoYoRadius.pill,
            pressed: s.pressed,
            selected: selected,
            enabled: s.enabled,
            // Recessed chips repeat along a scrolling row: the cheap edge.
            lite: true,
            ring: s.focused ? GoYo.accent : null,
            ringWidth: s.focused ? 2 : 1.5,
            padding: padding,
            child: content,
          ),
        );
      },
    );
  }
}

/// A category pill floating over the Explore map, drawn to its reference.
///
/// At rest: a semi-opaque face ([GoYo.mapChipSurface]) with a soft shade
/// thrown to its lower right and a highlight at its upper left, both kept
/// outside the pill. [pressedIn]: the button has gone in. A raised rim
/// ([GoYo.mapChipSurfacePressed], [GoYo.mapChipRimWidth] wide, with a fine
/// [GoYo.mapChipRimEdge] border) stands round a sunken well
/// ([GoYo.mapChipWell]) that the rim shades along its top
/// ([GoYo.mapChipInnerShadows]); outside, only a small soft shadow is left
/// ([GoYo.mapChipShadowPressed]). The rim grows in as the button goes down.
/// Shape and size never change; only the painting does, so the row does not
/// shift.
class SoftMapPill extends StatelessWidget {
  const SoftMapPill({
    super.key,
    required this.pressedIn,
    this.pressed = false,
    this.focused = false,
    this.enabled = true,
    this.padding = EdgeInsets.zero,
    this.child,
  });

  /// Selected: all the way down, and it stays there.
  final bool pressedIn;

  /// A finger is on it: most of the way down, released on lift.
  final bool pressed;

  /// Keyboard or switch focus: a 2px accent ring, the only border it draws.
  final bool focused;
  final bool enabled;
  final EdgeInsetsGeometry padding;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final target = pressedIn ? 1.0 : (pressed ? 0.6 : 0.0);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: target),
      duration: pressed && !pressedIn ? GoYoMotion.press : GoYoMotion.quick,
      curve: GoYoMotion.settleCurve,
      builder: (context, t, content) {
        final face =
            Color.lerp(GoYo.mapChipSurface, GoYo.mapChipSurfacePressed, t)!;
        return CustomPaint(
          painter: _MapPillPainter(
            t: t,
            face: enabled ? face : face.withValues(alpha: face.a * 0.6),
            well: GoYo.mapChipWell,
            rimEdge: GoYo.mapChipRimEdge,
            outer: BoxShadow.lerpList(
                GoYo.mapChipShadow, GoYo.mapChipShadowPressed, t)!,
            inner: GoYo.mapChipInnerShadows,
          ),
          child: content,
        );
      },
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(GoYoRadius.pill),
          border: focused ? Border.all(color: GoYo.accent, width: 2) : null,
        ),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Paints [SoftMapPill]: outer shadows clipped to the outside of the pill,
/// the face (the rim, once pressed), then — faded in by [t] — the border, the
/// sunken well and the well's shading clipped inside it.
class _MapPillPainter extends CustomPainter {
  _MapPillPainter({
    required this.t,
    required this.face,
    required this.well,
    required this.rimEdge,
    required this.outer,
    required this.inner,
  });

  /// 0 at rest, 1 pressed in.
  final double t;
  final Color face;
  final Color well;
  final Color rimEdge;
  final List<BoxShadow> outer;
  final List<BoxShadow> inner;

  // The reference gives CSS blur radii; CSS draws them at sigma = blur / 2.
  static double _sigma(double blur) => blur / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(math.min(GoYoRadius.pill, size.shortestSide / 2)),
    );
    var reach = 0.0;
    for (final s in [...outer, ...inner]) {
      reach = math.max(reach, s.blurRadius * 1.5 + s.offset.distance);
    }
    final bounds = rrect.outerRect.inflate(reach + 2);

    // Outside only: a translucent face must not show its shadow through it.
    canvas.save();
    canvas.clipPath(Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(bounds)
      ..addRRect(rrect));
    for (final s in outer) {
      if (s.color.a == 0) continue;
      canvas.drawRRect(
        rrect.shift(s.offset),
        Paint()
          ..color = s.color
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, _sigma(s.blurRadius)),
      );
    }
    canvas.restore();

    canvas.drawRRect(rrect, Paint()..color = face);

    if (t <= 0) return;

    // The border: a fine line round the rim's outer edge.
    canvas.drawRRect(
      rrect.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = rimEdge.withValues(alpha: rimEdge.a * t),
    );

    // The well: the face gone in, the rim growing round it as it sinks.
    final wellRect = rrect.deflate(GoYo.mapChipRimWidth * t);
    canvas.drawRRect(wellRect, Paint()..color = Color.lerp(face, well, t)!);

    // CSS `inset`: the well's inverse, moved by the offset, blurred and kept
    // inside it. A downward offset leaves colour along the top edge.
    canvas.save();
    canvas.clipRRect(wellRect);
    for (final s in inner) {
      canvas.drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(bounds)
          ..addRRect(wellRect.shift(s.offset)),
        Paint()
          ..color = s.color.withValues(alpha: s.color.a * t)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, _sigma(s.blurRadius)),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MapPillPainter old) =>
      old.t != t ||
      old.face != face ||
      old.well != well ||
      old.rimEdge != rimEdge ||
      !listEquals(old.outer, outer) ||
      !listEquals(old.inner, inner);
}

/// A segmented control: a recessed track with a raised thumb that slides to
/// the chosen segment.
class SoftSegmented<T> extends StatelessWidget {
  const SoftSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
  });

  final List<(T value, String label)> segments;
  final T selected;
  final ValueChanged<T>? onChanged;

  static const double _height = 44;
  static const double _inset = GoYoSpace.xs;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final index = segments.indexWhere((s) => s.$1 == selected);
    final calm = GoYoMotion.calm(context);
    return SizedBox(
      height: _height,
      child: SoftSurface(
        depth: GoYoDepth.inset,
        radius: GoYoRadius.control,
        edge: true,
        child: LayoutBuilder(builder: (context, box) {
          final w = (box.maxWidth - _inset * 2) / segments.length;
          return Stack(
            children: [
              if (index >= 0)
                AnimatedPositioned(
                  // Critically damped: a segment that merely changed does not
                  // bounce.
                  duration: calm ? Duration.zero : GoYoMotion.settle,
                  curve: GoYoMotion.settleCurve,
                  left: _inset + w * index,
                  top: _inset,
                  bottom: _inset,
                  width: w,
                  child: const SoftSurface(
                    radius: GoYoRadius.chip,
                  ),
                ),
              Row(
                children: [
                  const SizedBox(width: _inset),
                  for (final (value, label) in segments)
                    Expanded(
                      child: SoftPressable(
                        scale: false,
                        selected: value == selected,
                        semanticLabel: label,
                        onTap: onChanged == null ? null : () => onChanged!(value),
                        builder: (context, s) => Center(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoYoType.strongSmall.copyWith(
                              color: value == selected
                                  ? GoYo.ink
                                  : GoYo.textMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(width: _inset),
                ],
              ),
            ],
          );
        }),
      ),
    );
  }
}

// ── Fields ─────────────────────────────────────────────────────────────────

/// The recessed field border: an inner shadow, then an edge or a ring.
///
/// A border rather than a wrapper, so the field keeps everything an
/// `InputDecorator` gives it for free — the focus animation between states,
/// the error text laid out below with its semantics, the hint, the counter.
class SoftInsetBorder extends InputBorder {
  const SoftInsetBorder({
    super.borderSide = const BorderSide(),
    this.radius = GoYoRadius.control,
    this.depth = 1,
  });

  final double radius;

  /// Recess strength, 0..1. Disabled fields are shallower.
  final double depth;

  /// Filled-style, not outline-style: a floating label then rests INSIDE the
  /// recess. As an outline the decorator lifts the label onto the edge line
  /// and cuts a gap in it, which this border does not draw — the label sat on
  /// top of the stroke.
  @override
  bool get isOutline => false;

  @override
  SoftInsetBorder copyWith({BorderSide? borderSide, double? radius, double? depth}) =>
      SoftInsetBorder(
        borderSide: borderSide ?? this.borderSide,
        radius: radius ?? this.radius,
        depth: depth ?? this.depth,
      );

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(borderSide.width);

  @override
  SoftInsetBorder scale(double t) => SoftInsetBorder(
        borderSide: borderSide.scale(t),
        radius: radius * t,
        depth: depth,
      );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is SoftInsetBorder) {
      return SoftInsetBorder(
        borderSide: BorderSide.lerp(a.borderSide, borderSide, t),
        radius: a.radius + (radius - a.radius) * t,
        depth: a.depth + (depth - a.depth) * t,
      );
    }
    return super.lerpFrom(a, t);
  }

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) {
    if (b is SoftInsetBorder) {
      return SoftInsetBorder(
        borderSide: BorderSide.lerp(borderSide, b.borderSide, t),
        radius: radius + (b.radius - radius) * t,
        depth: depth + (b.depth - depth) * t,
      );
    }
    return super.lerpTo(b, t);
  }

  RRect _rrect(Rect rect) => RRect.fromRectAndRadius(
        rect,
        Radius.circular(radius.clamp(0, rect.shortestSide / 2)),
      );

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_rrect(rect).deflate(borderSide.width));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_rrect(rect));

  @override
  bool get preferPaintInterior => true;

  @override
  void paintInterior(Canvas canvas, Rect rect, Paint paint,
      {TextDirection? textDirection}) {
    canvas.drawRRect(_rrect(rect), paint);
  }

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0.0,
    double gapPercentage = 0.0,
    TextDirection? textDirection,
  }) {
    final rrect = _rrect(rect);
    _paintInset(canvas, rrect, depth);
    if (borderSide.style == BorderStyle.none || borderSide.width == 0) return;
    canvas.drawRRect(
      rrect.deflate(borderSide.width / 2),
      borderSide.toPaint(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SoftInsetBorder &&
      other.borderSide == borderSide &&
      other.radius == radius &&
      other.depth == depth;

  @override
  int get hashCode => Object.hash(borderSide, radius, depth);
}

/// [SoftField]'s recess as a bare [InputDecoration], for a field that has to
/// stay a raw `TextField` or a dropdown: a composer that grows, a counter
/// that is hidden, a `DropdownButtonFormField`. Same fill, and every border
/// variant stated so no theme can reach in.
InputDecoration softInputDecoration({
  String? hint,
  String? helperText,
  String? errorText,
  bool enabled = true,
  Widget? prefixIcon,
  Widget? suffixIcon,
  EdgeInsetsGeometry? contentPadding,
  double radius = GoYoRadius.control,
}) {
  SoftInsetBorder border(Color colour, {double width = 1, double depth = 1}) =>
      SoftInsetBorder(
        borderSide: BorderSide(color: colour, width: width),
        radius: radius,
        depth: depth,
      );
  return InputDecoration(
    hintText: hint,
    hintStyle: GoYoType.body.copyWith(color: GoYo.textMuted),
    helperText: helperText,
    helperStyle: GoYoType.caption,
    errorText: errorText,
    errorStyle: GoYoType.caption.copyWith(color: GoYo.danger),
    errorMaxLines: 3,
    filled: true,
    fillColor: enabled
        ? GoYo.surfaceInset
        : Color.lerp(GoYo.surfaceInset, GoYo.ground, 0.5),
    isDense: true,
    contentPadding: contentPadding ??
        const EdgeInsets.symmetric(
          horizontal: GoYoSpace.lg,
          vertical: GoYoSpace.md + 2,
        ),
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    border: border(GoYo.lineStrong),
    enabledBorder: border(GoYo.lineStrong),
    disabledBorder: border(GoYo.line, depth: 0.4),
    focusedBorder: border(GoYo.accent, width: 2),
    errorBorder: border(GoYo.danger, width: 1.5),
    focusedErrorBorder: border(GoYo.danger, width: 2),
  );
}

/// A text field in the soft system: a visible label above a recessed well.
///
/// The label sits ABOVE the field rather than floating inside it, so it is
/// always readable and never collides with the recess shading. Error text
/// stays below the field, where the decorator gives it native semantics; a
/// warning icon joins it, so an error is never colour alone.
class SoftField extends StatelessWidget {
  const SoftField({
    super.key,
    this.controller,
    this.focusNode,
    this.label,
    this.hint,
    this.helperText,
    this.errorText,
    this.success = false,
    this.enabled = true,
    this.prefixIcon,
    this.suffix,
    this.keyboardType,
    this.textInputAction,
    this.textCapitalization = TextCapitalization.none,
    this.inputFormatters,
    this.obscureText = false,
    this.autofocus = false,
    this.maxLines = 1,
    this.maxLength,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? label;
  final String? hint;
  final String? helperText;
  final String? errorText;

  /// The value was checked and is good: a success tick at the end.
  final bool success;
  final bool enabled;
  final IconData? prefixIcon;
  final Widget? suffix;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextCapitalization textCapitalization;
  final List<TextInputFormatter>? inputFormatters;
  final bool obscureText;
  final bool autofocus;
  final int? maxLines;
  final int? maxLength;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final hasError = errorText != null;
    Widget? trailing = suffix;
    if (hasError) {
      trailing = Icon(Icons.error_outline_rounded,
          size: GoYoIconSize.regular, color: GoYo.danger);
    } else if (success) {
      trailing = Icon(Icons.check_circle_rounded,
          size: GoYoIconSize.regular, color: GoYo.success);
    }

    final field = TextField(
      controller: controller,
      focusNode: focusNode,
      enabled: enabled,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      textCapitalization: textCapitalization,
      inputFormatters: inputFormatters,
      obscureText: obscureText,
      autofocus: autofocus,
      maxLines: maxLines,
      maxLength: maxLength,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      style: GoYoType.body.copyWith(
          color: enabled ? GoYo.ink : GoYo.textMuted),
      cursorColor: GoYo.accent,
      decoration: softInputDecoration(
        hint: hint,
        helperText: helperText,
        errorText: errorText,
        enabled: enabled,
        prefixIcon: prefixIcon == null
            ? null
            : Icon(prefixIcon, size: GoYoIconSize.regular, color: GoYo.textMuted),
        suffixIcon: trailing,
      ),
    );

    if (label == null) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(
              left: GoYoSpace.xs, bottom: GoYoSpace.sm),
          child: Text(
            label!,
            style: GoYoType.strongSmall.copyWith(
              color: hasError ? GoYo.danger : GoYo.ink,
            ),
          ),
        ),
        field,
      ],
    );
  }
}

// ── Status and structure ───────────────────────────────────────────────────

/// A progress bar: a recessed track with a filled bar.
class SoftProgressBar extends StatelessWidget {
  const SoftProgressBar({
    super.key,
    required this.value,
    this.color,
    this.height = 10,
    this.semanticLabel,
  });

  /// 0..1.
  final double value;
  final Color? color;
  final double height;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final v = value.isNaN ? 0.0 : value.clamp(0.0, 1.0);
    return Semantics(
      label: semanticLabel,
      value: '${(v * 100).round()}%',
      child: SizedBox(
        height: height,
        child: SoftSurface(
          depth: GoYoDepth.inset,
          lite: true,
          radius: GoYoRadius.pill,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: v),
            duration: GoYoMotion.calm(context) ? Duration.zero : GoYoMotion.settle,
            curve: GoYoMotion.settleCurve,
            builder: (context, t, _) => FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: t,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: color ?? GoYo.accent,
                  borderRadius: BorderRadius.circular(GoYoRadius.pill),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The body of a bottom sheet: a floating surface with a grab handle.
///
/// Open with `showModalBottomSheet(backgroundColor: Colors.transparent, ...)`
/// so this, not the route, owns the colour and the corners.
class SoftSheet extends StatelessWidget {
  const SoftSheet({
    super.key,
    required this.child,
    this.handle = true,
    this.padding = const EdgeInsets.fromLTRB(
        GoYoSpace.xl, GoYoSpace.sm, GoYoSpace.xl, GoYoSpace.xl),
    this.onGround = false,
    this.fill = false,
  });

  final Widget child;
  final bool handle;
  final EdgeInsetsGeometry padding;

  /// Paint the page ground instead of the floating surface — for a sheet that
  /// is really a second page holding soft cards (the Explore places list).
  final bool onGround;

  /// The child fills the sheet and owns its own handle and insets — for a
  /// `DraggableScrollableSheet`, whose list must be the whole sheet or the
  /// drag stops at the handle.
  final bool fill;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final decoration = BoxDecoration(
      color: onGround ? GoYo.ground : GoYo.floatSurface,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(GoYoRadius.sheet),
      ),
      // The drop points up: a sheet rises over what is below it.
      boxShadow: [
        for (final s in GoYo.floatShadow)
          s.copyWith(offset: Offset(0, -s.offset.dy)),
      ],
    );
    if (fill) {
      return DecoratedBox(
        decoration: decoration,
        child: SoftGround(
          floating: !onGround,
          child: Padding(padding: padding, child: child),
        ),
      );
    }
    return DecoratedBox(
      decoration: decoration,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (handle)
              Center(
                child: Padding(
                  padding: const EdgeInsets.only(top: GoYoSpace.md),
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: GoYo.lineStrong.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            Flexible(
              child: SoftGround(
                floating: !onGround,
                child: Padding(padding: padding, child: child),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum SoftTone { neutral, accent, brass, success, danger }

Color _toneColour(SoftTone tone) => switch (tone) {
      SoftTone.neutral => GoYo.textMuted,
      SoftTone.accent => GoYo.accent,
      SoftTone.brass => GoYo.brassInk,
      SoftTone.success => GoYo.success,
      SoftTone.danger => GoYo.danger,
    };

/// A tint that stays opaque: GoYo's contrast tests measure opaque pairs, and
/// a translucent fill reads differently on every surface it lands on.
Color _toneTint(SoftTone tone, Color over) => switch (tone) {
      SoftTone.success => GoYo.successTint,
      SoftTone.danger => GoYo.dangerTint,
      SoftTone.neutral => GoYo.surfaceInset,
      SoftTone.accent =>
        Color.alphaBlend(GoYo.verdigris.withValues(alpha: 0.14), over),
      SoftTone.brass =>
        Color.alphaBlend(GoYo.brass.withValues(alpha: 0.16), over),
    };

/// A small recessed label: a status, a count, a category.
class SoftPill extends StatelessWidget {
  const SoftPill({
    super.key,
    required this.label,
    this.tone = SoftTone.neutral,
    this.icon,
    this.leading,
  });

  final String label;
  final SoftTone tone;
  final IconData? icon;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final fg = tone == SoftTone.neutral ? GoYo.ink : _toneColour(tone);
    return SoftSurface(
      depth: GoYoDepth.inset,
      lite: true,
      color: _toneTint(tone, GoYo.surfaceInset),
      radius: GoYoRadius.pill,
      padding: const EdgeInsets.symmetric(
          horizontal: GoYoSpace.md, vertical: GoYoSpace.xs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[
            leading!,
            const SizedBox(width: GoYoSpace.sm),
          ] else if (icon != null) ...[
            Icon(icon, size: GoYoIconSize.small, color: fg),
            const SizedBox(width: GoYoSpace.xs),
          ],
          Text(label, style: GoYoType.caption.copyWith(
              color: fg, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

/// The recessed square that holds a row's icon.
///
/// Seventeen screens drew this by hand as a 38px verdigris wash; a recess
/// says "this belongs to the row" without another tinted block of colour.
class SoftIconTile extends StatelessWidget {
  const SoftIconTile({
    super.key,
    required this.icon,
    this.tone = SoftTone.accent,
    this.size = 40,
    this.iconSize = GoYoIconSize.regular,
  });

  final IconData icon;
  final SoftTone tone;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return SizedBox(
      width: size,
      height: size,
      child: SoftSurface(
        depth: GoYoDepth.inset,
        lite: true,
        radius: GoYoRadius.control,
        child: Center(
          child: Icon(icon, size: iconSize, color: _toneColour(tone)),
        ),
      ),
    );
  }
}

/// A page's title row: the back control, the title, and any actions.
///
/// Thirteen screens drew their own back button — some a 42px bordered box,
/// some an IconButton, one a bare circle — so the way out of a screen looked
/// different on every screen. One header means one way out.
class SoftPageHeader extends StatelessWidget {
  const SoftPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.onBack,
    this.showBack = true,
    this.actions = const [],
  });

  final String title;
  final String? subtitle;

  /// Defaults to popping the route.
  final VoidCallback? onBack;
  final bool showBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return Row(
      children: [
        if (showBack) ...[
          SoftIconButton.back(onPressed: onBack),
          const SizedBox(width: GoYoSpace.md),
        ],
        Expanded(
          child: Semantics(
            header: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title,
                    style: GoYoType.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                if (subtitle != null)
                  Text(subtitle!,
                      style: GoYoType.caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        ),
        for (final action in actions) ...[
          const SizedBox(width: GoYoSpace.sm),
          action,
        ],
      ],
    );
  }
}

/// A raised card that holds a list of rows, divided by hairlines that start
/// after the rows' icons.
///
/// The settings pattern: the group is the one raised surface and the rows
/// inside it are flat, rather than every row lifting itself — which reads as
/// a pile of buttons and costs a blurred shadow per row.
class SoftGroup extends StatelessWidget {
  const SoftGroup({
    super.key,
    required this.children,
    this.dividerIndent = 68,
  });

  final List<Widget> children;

  /// Where the hairline starts: past a row's 40px icon tile and its gap.
  final double dividerIndent;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(Padding(
          padding: EdgeInsets.only(left: dividerIndent, right: GoYoSpace.lg),
          // GoYo.line alone is 1.05:1 on the soft ground; a divider should be
          // quiet, not absent.
          child: Container(
              height: 1, color: GoYo.lineStrong.withValues(alpha: 0.22)),
        ));
      }
      rows.add(children[i]);
    }
    return SoftSurface(
      radius: GoYoRadius.card,
      // Row press tints are clipped to the card's corners.
      clipChild: true,
      padding: const EdgeInsets.symmetric(vertical: GoYoSpace.xs),
      child: Column(mainAxisSize: MainAxisSize.min, children: rows),
    );
  }
}

/// One row of a [SoftGroup]: an icon, a title and subtitle, and a trailing
/// chevron, control or value.
///
/// * With [onTap], it is a button; a chevron shows when [chevron] is true,
///   which is right for a row that GOES somewhere and wrong for one that
///   DOES something.
/// * [SoftListRow.toggle] holds a switch, and the whole row flips it.
/// * With neither, it is plain information.
class SoftListRow extends StatelessWidget {
  const SoftListRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.tone = SoftTone.accent,
    this.leading,
    this.trailing,
    this.onTap,
    this.chevron = true,
    this.destructive = false,
    this.enabled = true,
    this.semanticLabel,
  })  : _toggleValue = null,
        _onToggle = null;

  const SoftListRow.toggle({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.tone = SoftTone.accent,
    this.leading,
    required bool value,
    required ValueChanged<bool>? onChanged,
    this.enabled = true,
  })  : _toggleValue = value,
        _onToggle = onChanged,
        trailing = null,
        onTap = null,
        chevron = false,
        destructive = false,
        semanticLabel = null;

  final String title;
  final String? subtitle;
  final IconData? icon;
  final SoftTone tone;

  /// Replaces the icon tile — an avatar, an illustration.
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool chevron;

  /// Red title and tile: "Delete account", "Log out".
  final bool destructive;

  /// A disabled row stays visible at half strength and takes no taps — for
  /// work already in flight, where hiding the row would lose the context.
  final bool enabled;
  final String? semanticLabel;
  final bool? _toggleValue;
  final ValueChanged<bool>? _onToggle;

  bool get _isToggle => _toggleValue != null;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final fg = destructive ? GoYo.danger : GoYo.ink;
    Widget content(bool pressed) => AnimatedContainer(
          duration: GoYoMotion.press,
          color: pressed
              ? GoYo.ink.withValues(alpha: 0.05)
              : Colors.transparent,
          padding: const EdgeInsets.symmetric(
              horizontal: GoYoSpace.lg, vertical: GoYoSpace.md),
          child: Opacity(
            opacity: enabled ? 1 : 0.5,
            child: Row(
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: GoYoSpace.md),
                ] else if (icon != null) ...[
                  SoftIconTile(
                    icon: icon!,
                    tone: destructive ? SoftTone.danger : tone,
                  ),
                  const SizedBox(width: GoYoSpace.md),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: GoYoType.strong.copyWith(color: fg)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle!, style: GoYoType.caption),
                      ],
                    ],
                  ),
                ),
                if (_isToggle) ...[
                  const SizedBox(width: GoYoSpace.sm),
                  Switch(
                    value: _toggleValue!,
                    onChanged: enabled ? _onToggle : null,
                  ),
                ] else if (trailing != null) ...[
                  const SizedBox(width: GoYoSpace.sm),
                  trailing!,
                ] else if (chevron && onTap != null)
                  Icon(Icons.chevron_right_rounded,
                      size: GoYoIconSize.regular, color: GoYo.textMuted),
              ],
            ),
          ),
        );

    if (_isToggle) {
      // One announcement for the row and its switch, and the whole row is
      // the target — a 40px switch at the edge of a wide row is easy to miss.
      return MergeSemantics(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled && _onToggle != null
              ? () => _onToggle(!_toggleValue!)
              : null,
          child: content(false),
        ),
      );
    }
    if (onTap == null) return content(false);
    return SoftPressable(
      onTap: enabled ? onTap : null,
      scale: false,
      semanticLabel: semanticLabel,
      builder: (context, s) => content(s.pressed),
    );
  }
}

/// Nothing to show yet: an icon, what is missing, and what to do about it.
class SoftEmptyState extends StatelessWidget {
  const SoftEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.tone = SoftTone.neutral,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  final SoftTone tone;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: GoYoSpace.xl, vertical: GoYoSpace.xxl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SoftIconTile(
            icon: icon,
            tone: tone,
            size: 64,
            iconSize: GoYoIconSize.display,
          ),
          const SizedBox(height: GoYoSpace.lg),
          Text(title, style: GoYoType.heading, textAlign: TextAlign.center),
          if (message != null) ...[
            const SizedBox(height: GoYoSpace.xs),
            Text(message!,
                style: GoYoType.subtle, textAlign: TextAlign.center),
          ],
          if (action != null) ...[
            const SizedBox(height: GoYoSpace.lg),
            action!,
          ],
        ],
      ),
    );
  }
}

/// A status message in the flow of the page: something went wrong, something
/// worked, or something worth knowing. Always an icon AND words.
class SoftNotice extends StatelessWidget {
  const SoftNotice.info({
    super.key,
    required this.message,
    this.title,
    this.action,
    this.icon,
  }) : tone = SoftTone.accent;

  const SoftNotice.success({
    super.key,
    required this.message,
    this.title,
    this.action,
    this.icon,
  }) : tone = SoftTone.success;

  const SoftNotice.warning({
    super.key,
    required this.message,
    this.title,
    this.action,
    this.icon,
  }) : tone = SoftTone.brass;

  const SoftNotice.error({
    super.key,
    required this.message,
    this.title,
    this.action,
    this.icon,
  }) : tone = SoftTone.danger;

  final String message;
  final String? title;
  final Widget? action;
  final IconData? icon;
  final SoftTone tone;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final fg = _toneColour(tone);
    final glyph = icon ??
        switch (tone) {
          SoftTone.success => Icons.check_circle_rounded,
          SoftTone.danger => Icons.error_outline_rounded,
          SoftTone.brass => Icons.warning_amber_rounded,
          _ => Icons.info_outline_rounded,
        };
    return Semantics(
      liveRegion: tone == SoftTone.danger,
      container: true,
      child: SoftSurface(
        depth: GoYoDepth.flat,
        color: _toneTint(tone, GoYo.ground),
        radius: GoYoRadius.control,
        padding: const EdgeInsets.all(GoYoSpace.lg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(glyph, size: GoYoIconSize.large, color: fg),
            const SizedBox(width: GoYoSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (title != null) ...[
                    Text(title!, style: GoYoType.strong),
                    const SizedBox(height: GoYoSpace.xs),
                  ],
                  Text(message,
                      style: GoYoType.subtle.copyWith(color: GoYo.ink)),
                  if (action != null) ...[
                    const SizedBox(height: GoYoSpace.md),
                    action!,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A placeholder for content that is still loading. Static on purpose — see
/// rule 4 at the top of this file.
class SoftSkeleton extends StatelessWidget {
  const SoftSkeleton({
    super.key,
    this.width,
    required this.height,
    this.radius = GoYoRadius.control,
  });

  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    return ExcludeSemantics(
      child: SizedBox(
        width: width,
        height: height,
        child: SoftSurface(
          depth: GoYoDepth.inset,
          lite: true,
          radius: radius,
        ),
      ),
    );
  }
}

/// A section title, with an optional action at the end ("See all").
class SoftSectionHeader extends StatelessWidget {
  const SoftSectionHeader({
    super.key,
    required this.title,
    this.actionLabel,
    this.onAction,
    this.icon,
  });

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  /// A leading accent glyph in place of the accent bar, with a heavier title
  /// and the action shown as "See all ›" — the Home layout.
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    if (icon == null) {
      return Row(
        children: [
          Container(
            width: 4,
            height: 18,
            decoration: BoxDecoration(
              color: GoYo.accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: GoYoSpace.sm + 2),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(title, style: GoYoType.heading),
            ),
          ),
          if (actionLabel != null)
            SoftButton.tertiary(
              label: actionLabel!,
              onPressed: onAction,
              compact: true,
            ),
        ],
      );
    }
    return Row(
      children: [
        Icon(icon, size: GoYoIconSize.large, color: GoYo.accent),
        const SizedBox(width: GoYoSpace.sm + 2),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: GoYoType.heading.copyWith(fontWeight: FontWeight.w800),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        if (actionLabel != null)
          SoftPressable(
            onTap: onAction,
            scale: false,
            semanticLabel: '$actionLabel, $title',
            builder: (context, s) => ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.only(left: GoYoSpace.sm),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      actionLabel!,
                      style: GoYoType.strongSmall.copyWith(
                        color: s.pressed
                            ? GoYo.accent.withValues(alpha: 0.6)
                            : GoYo.accent,
                        decoration:
                            s.focused ? TextDecoration.underline : null,
                      ),
                    ),
                    Icon(Icons.chevron_right_rounded,
                        size: GoYoIconSize.regular, color: GoYo.accent),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// A small dark translucent label laid over a photo: a rating, a rank. Dark
/// in both themes, because it is read against the picture, not the page.
class SoftGlassPill extends StatelessWidget {
  const SoftGlassPill({
    super.key,
    required this.label,
    this.icon,
    this.iconColor,
    this.round = false,
  });

  final String label;
  final IconData? icon;

  /// The glyph's colour; brass by default, the colour of a star.
  final Color? iconColor;

  /// A circle sized to its label, for a single figure like a rank number.
  final bool round;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final text = Text(
      label,
      style: GoYoType.caption
          .copyWith(color: Colors.white, fontWeight: FontWeight.w700),
    );
    return Container(
      constraints: round
          ? const BoxConstraints(minWidth: 26, minHeight: 26)
          : null,
      padding: round
          ? const EdgeInsets.all(GoYoSpace.xs)
          : const EdgeInsets.symmetric(
              horizontal: GoYoSpace.sm, vertical: GoYoSpace.xs),
      decoration: BoxDecoration(
        color: GoYo.abyss.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(GoYoRadius.pill),
        border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
      ),
      alignment: round ? Alignment.center : null,
      child: icon == null
          ? text
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon,
                    size: GoYoIconSize.small, color: iconColor ?? GoYo.brass),
                const SizedBox(width: 3),
                text,
              ],
            ),
    );
  }
}
