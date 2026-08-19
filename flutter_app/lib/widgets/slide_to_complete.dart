import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../app_theme.dart';

/// Popup shown when a slide-to-complete is rejected because the user is
/// too far from the spot. [distanceLine] optionally leads with how far
/// away they currently are (e.g. "You are 3.2 km away").
Future<void> showStandCloserPopup(BuildContext context,
    {String? distanceLine}) {
  return showDialog<void>(
    context: context,
    builder: (dCtx) => AlertDialog(
      backgroundColor: GoYo.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          const Icon(Icons.location_off_rounded, color: GoYo.amber, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Too far away',
              style: GoogleFonts.inter(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: GoYo.ink,
              ),
            ),
          ),
        ],
      ),
      content: Text(
        [
          if (distanceLine != null && distanceLine.isNotEmpty) distanceLine,
          'Stand within 150 meters of the spot to complete it.',
        ].join('\n'),
        style: TextStyle(fontSize: 13.5, color: GoYo.textMuted, height: 1.5),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(dCtx),
          style: FilledButton.styleFrom(
            backgroundColor: GoYo.teal,
            foregroundColor: GoYo.navy,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child:
              const Text('Got it', style: TextStyle(fontWeight: FontWeight.w800)),
        ),
      ],
    ),
  );
}

/// A game-style "slide to complete" button.
///
/// The thumb must be dragged all the way to the right to fire [onCompleted].
/// While [busy] is true a spinner replaces the thumb icon and dragging is
/// disabled. The widget snaps back if released early or if the claim fails.
class SlideToComplete extends StatefulWidget {
  final String label;
  final bool busy;
  final bool enabled;
  final Future<bool> Function() onCompleted;
  final Color trackColor;
  final Color thumbColor;
  final Color labelColor;

  const SlideToComplete({
    super.key,
    required this.label,
    required this.onCompleted,
    this.busy = false,
    this.enabled = true,
    this.trackColor = const Color(0xFF14313D),
    this.thumbColor = const Color(0xFF27C0A8),
    this.labelColor = Colors.white,
  });

  @override
  State<SlideToComplete> createState() => _SlideToCompleteState();
}

class _SlideToCompleteState extends State<SlideToComplete> {
  static const double _height = 58;
  static const double _thumbSize = 48;
  double _drag = 0; // 0..1
  bool _claiming = false;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final trackWidth = constraints.maxWidth;
        final maxDrag = trackWidth - _thumbSize - 10;
        final busy = widget.busy || _claiming;

        return GestureDetector(
          onHorizontalDragUpdate: busy || !widget.enabled
              ? null
              : (d) => setState(() {
                    _drag = (_drag + d.delta.dx / maxDrag).clamp(0.0, 1.0);
                  }),
          onHorizontalDragEnd: busy || !widget.enabled
              ? null
              : (_) async {
                  if (_drag >= 0.92) {
                    setState(() {
                      _drag = 1.0;
                      _claiming = true;
                    });
                    final ok = await widget.onCompleted();
                    if (!mounted) return;
                    setState(() {
                      _claiming = false;
                      if (!ok) _drag = 0; // snap back on rejection
                    });
                  } else {
                    setState(() => _drag = 0);
                  }
                },
          child: Container(
            height: _height,
            decoration: BoxDecoration(
              color: widget.enabled
                  ? widget.trackColor
                  : widget.trackColor.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(_height / 2),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Progress fill behind the thumb
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: _thumbSize + 10 + maxDrag * _drag,
                  child: Container(
                    decoration: BoxDecoration(
                      color: widget.thumbColor.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(_height / 2),
                    ),
                  ),
                ),
                // Label with a subtle arrow hint; padded clear of the thumb
                // and ellipsised so long labels never overflow the track.
                Positioned(
                  left: _thumbSize + 10,
                  right: 12,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 150),
                    opacity: _drag > 0.5 ? 0.0 : 1.0,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            widget.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: widget.labelColor,
                              fontWeight: FontWeight.w800,
                              fontSize: 14.5,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(Icons.keyboard_double_arrow_right_rounded,
                            color: widget.labelColor.withValues(alpha: 0.8),
                            size: 20),
                      ],
                    ),
                  ),
                ),
                // Thumb
                Positioned(
                  left: 5 + maxDrag * _drag,
                  child: Container(
                    width: _thumbSize,
                    height: _thumbSize,
                    decoration: BoxDecoration(
                      color: widget.enabled
                          ? widget.thumbColor
                          : widget.thumbColor.withValues(alpha: 0.5),
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.25),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: busy
                        ? const Padding(
                            padding: EdgeInsets.all(13),
                            child: CircularProgressIndicator(
                              strokeWidth: 2.4,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.flag_rounded,
                            color: Colors.white, size: 24),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
