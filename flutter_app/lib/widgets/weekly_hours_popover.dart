import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../models/place_hours.dart';
import 'soft.dart';

/// A spot's week of opening hours, opened from the time on its spot card.
///
/// Presented the way [TripNotesPopover] presents a trip's notes, because that
/// is the house pattern for something to read rather than act on: blurred
/// scrim, translucent card scaling out of the line that was tapped, dismissed
/// by the scrim, the close button, or Back.
///
/// The card opens at once. With [initial] (the spot card fetched the week when
/// it opened) the days are already there; without it the frame of seven days
/// shows while [load] runs. A load that comes back null is a failure and is
/// shown as one -- with the spot's [usualHours] if it has any and a way to try
/// again -- never as the hours.
class WeeklyHoursPopover {
  WeeklyHoursPopover._();

  static Future<void> show({
    required BuildContext context,
    required Future<WeekHours?> Function() load,
    WeekHours? initial,
    String? usualHours,
    GlobalKey? anchorKey,
    DateTime Function()? now,
  }) async {
    HapticFeedback.selectionClick();

    final screen = MediaQuery.of(context).size;
    Offset origin = Offset(screen.width / 2, screen.height / 3);
    final box = anchorKey?.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      origin = box.localToGlobal(Offset.zero) + Offset(box.size.width / 2, box.size.height / 2);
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
      transitionBuilder: (ctx, anim, _, _) => _Layer(
        anim: anim,
        origin: origin,
        card: _HoursCard(
          load: load,
          initial: initial,
          usualHours: usualHours,
          now: now ?? DateTime.now,
        ),
      ),
    );
  }
}

class _Layer extends StatelessWidget {
  final Animation<double> anim;
  final Offset origin;
  final Widget card;

  const _Layer({required this.anim, required this.origin, required this.card});

  static const double cardWidth = 320;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Reduced motion is the same change delivered without movement.
    final calm = media.disableAnimations;
    final curved = CurvedAnimation(
      parent: anim,
      curve: calm ? Curves.easeOut : Curves.easeOutBack,
      reverseCurve: Curves.easeInCubic,
    );

    final screen = media.size;
    // Wider with the reader's text size, so "Wednesday" and its hours still
    // share a line at 1.3x; never wider than the screen.
    final width = media.textScaler.scale(cardWidth).clamp(0.0, screen.width - 24);
    // Centred: the hours line sits at the sheet's left edge, and a card pinned
    // under it hung off-centre on a phone (seen on the OnePlus, 2026-11-11).
    // It still grows out of the line -- the scale alignment below says where.
    final left = (screen.width - width) / 2;
    // Never taller than the screen it sits on; past that the days scroll.
    final maxHeight = screen.height - media.padding.top - media.padding.bottom - 24;
    // About the card's own height, so a line low on the sheet opens it upward
    // instead of off the bottom of the screen.
    final estimated = media.textScaler.scale(400.0).clamp(0.0, maxHeight);
    final below = origin.dy + 16;
    final top = (below + estimated > screen.height - media.padding.bottom - 12
            ? origin.dy - 16 - estimated
            : below)
        .clamp(media.padding.top + 12, (screen.height - estimated - 12).clamp(media.padding.top + 12, double.infinity));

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
                  filter: ImageFilter.blur(sigmaX: 18 * anim.value, sigmaY: 18 * anim.value),
                  child: Container(color: Colors.black.withValues(alpha: 0.28 * anim.value)),
                ),
              ),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            width: width,
            child: FadeTransition(
              opacity: anim,
              child: ScaleTransition(
                scale: calm ? const AlwaysStoppedAnimation(1.0) : curved,
                // Grows out of the line that was tapped, not out of its own middle.
                alignment: Alignment(
                  ((origin.dx - left) / width * 2 - 1).clamp(-1.0, 1.0),
                  origin.dy < top ? -1.0 : 1.0,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxHeight),
                  child: card,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HoursCard extends StatefulWidget {
  final Future<WeekHours?> Function() load;
  final WeekHours? initial;
  final String? usualHours;
  final DateTime Function() now;

  const _HoursCard({required this.load, required this.initial, required this.usualHours, required this.now});

  @override
  State<_HoursCard> createState() => _HoursCardState();
}

class _HoursCardState extends State<_HoursCard> {
  WeekHours? _week;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _week = widget.initial;
    if (_week == null) _fetch();
  }

  Future<void> _fetch() async {
    setState(() => _failed = false);
    WeekHours? week;
    try {
      week = await widget.load();
    } catch (_) {
      week = null;
    }
    if (!mounted) return;
    setState(() {
      _week = week;
      _failed = week == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final translucent = !MediaQuery.of(context).highContrast;
    final hairline = (GoYo.dark ? Colors.white : Colors.black).withValues(alpha: 0.09);
    final todayIndex = widget.now().weekday - 1;
    final week = _week;

    return DecoratedBox(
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
              color: GoYo.floatSurface.withValues(alpha: translucent ? 0.9 : 1.0),
              borderRadius: BorderRadius.circular(GoYoRadius.control),
              border: Border.all(color: (GoYo.dark ? Colors.white : Colors.black).withValues(alpha: 0.08)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
                  child: Row(
                    children: [
                      Icon(Icons.schedule_rounded, size: GoYoIconSize.small, color: GoYo.accent),
                      const SizedBox(width: GoYoSpace.sm),
                      Expanded(
                        child: Text(
                          'Opening hours',
                          style: GoYoType.strong.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.1),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: GoYoIconSize.regular),
                        color: GoYo.textMuted,
                        tooltip: 'Close',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                ),
                Container(height: 0.5, color: hairline),
                // The days scroll inside the card when the screen is too short
                // for all of them (a phone held sideways, large text).
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_failed)
                          _failure()
                        else
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Column(
                              children: [
                                for (var i = 0; i < 7; i++)
                                  _DayRow(name: WeekHours.dayNames[i], day: week?.days[i], isToday: i == todayIndex),
                              ],
                            ),
                          ),
                        if (!_failed && week?.lastEntryNote != null) ...[
                          Container(height: 0.5, color: hairline),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                            child: Text(week!.lastEntryNote!, style: GoYoType.caption),
                          ),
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
    );
  }

  Widget _failure() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Couldn't load this week's hours", style: GoYoType.strongSmall),
          if (widget.usualHours != null) ...[
            const SizedBox(height: 4),
            Text('Usual hours ${widget.usualHours}', style: GoYoType.caption),
          ],
          const SizedBox(height: GoYoSpace.md),
          SoftButton.secondary(
            label: 'Try again',
            icon: Icons.refresh_rounded,
            compact: true,
            onPressed: _fetch,
          ),
        ],
      ),
    );
  }
}

class _DayRow extends StatelessWidget {
  final String name;
  final DayHours? day; // null while the week is loading
  final bool isToday;

  const _DayRow({required this.name, required this.day, required this.isToday});

  @override
  Widget build(BuildContext context) {
    final d = day;
    final quiet = d == null || d.kind == DayHoursKind.closed || d.kind == DayHoursKind.unlisted;
    final weight = isToday ? FontWeight.w800 : FontWeight.w500;
    const tabular = [FontFeature.tabularFigures()];
    final spoken = d == null
        ? null
        : '$name${isToday ? ', today' : ''}, '
            '${d.kind == DayHoursKind.open ? '${d.opens} to ${d.closes}' : d.label}';

    return Semantics(
      label: spoken,
      excludeSemantics: spoken != null,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 8),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: isToday
            ? BoxDecoration(
                color: GoYo.accent.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(GoYoRadius.control - 4),
              )
            : null,
        child: Row(
          children: [
            Expanded(
              child: Text(
                name,
                style: GoYoType.body.copyWith(fontWeight: weight, color: isToday ? GoYo.ink : null),
              ),
            ),
            if (d == null)
              const SoftSkeleton(width: 92, height: 12, radius: 6)
            else
              // Flexible, so at the largest text sizes the hours wrap under
              // themselves instead of overflowing the row.
              Flexible(
                child: Text(
                  d.label,
                  textAlign: TextAlign.end,
                  style: GoYoType.body.copyWith(
                    fontWeight: weight,
                    fontFeatures: tabular,
                    color: quiet ? GoYo.textMuted : (isToday ? GoYo.ink : null),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
