import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app_theme.dart';

/// Full-screen confetti + badge celebration shown when a spot is completed.
///
/// Usage: `CelebrationOverlay.show(context, points: 10, level: 2, leveledUp: true);`
class CelebrationOverlay extends StatefulWidget {
  final int points;
  final int level;
  final bool leveledUp;
  final String placeName;

  const CelebrationOverlay({
    super.key,
    required this.points,
    required this.level,
    required this.leveledUp,
    required this.placeName,
  });

  static Future<void> show(
    BuildContext context, {
    required int points,
    required int level,
    required bool leveledUp,
    required String placeName,
  }) {
    return showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'celebration',
      barrierColor: Colors.black.withValues(alpha: 0.6),
      transitionDuration: GoYoMotion.quick,
      pageBuilder: (_, _, _) => CelebrationOverlay(
        points: points,
        level: level,
        leveledUp: leveledUp,
        placeName: placeName,
      ),
    );
  }

  @override
  State<CelebrationOverlay> createState() => _CelebrationOverlayState();
}

class _CelebrationOverlayState extends State<CelebrationOverlay>
    with TickerProviderStateMixin {
  late final AnimationController _confetti;
  late final AnimationController _pop;
  late final List<_Particle> _particles;

  @override
  void initState() {
    super.initState();
    _confetti = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 2600))
      ..forward();
    _pop = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 550))
      ..forward();
    final rnd = math.Random();
    _particles = List.generate(90, (_) => _Particle.random(rnd));
  }

  @override
  void dispose() {
    _confetti.dispose();
    _pop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: GestureDetector(
        onTap: () => Navigator.of(context).pop(),
        child: Stack(
          alignment: Alignment.center,
          children: [
            // Confetti layer
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _confetti,
                  builder: (_, _) => CustomPaint(
                    painter: _ConfettiPainter(_particles, _confetti.value),
                  ),
                ),
              ),
            ),
            // Badge card
            ScaleTransition(
              scale: CurvedAnimation(parent: _pop, curve: Curves.elasticOut),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 40),
                padding: const EdgeInsets.fromLTRB(28, 30, 28, 26),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF123240), Color(0xFF0B1F28)],
                  ),
                  borderRadius: BorderRadius.circular(GoYoRadius.sheet),
                  border: Border.all(
                      color: const Color(0xFF27C0A8).withValues(alpha: 0.55),
                      width: 1.4),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF27C0A8).withValues(alpha: 0.35),
                      blurRadius: 40,
                      spreadRadius: 2,
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.emoji_events_rounded,
                        color: Color(0xFFFFB020), size: 64),
                    const SizedBox(height: 14),
                    const Text(
                      'SPOT COMPLETED!',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 19,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.4,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      widget.placeName,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.75),
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF27C0A8).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(GoYoRadius.pill),
                      ),
                      child: Text(
                        '+${widget.points} XP',
                        style: const TextStyle(
                          color: Color(0xFF27C0A8),
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    if (widget.leveledUp) ...[
                      const SizedBox(height: 12),
                      Text(
                        '⬆ LEVEL ${widget.level} REACHED!',
                        style: const TextStyle(
                          color: Color(0xFFFFB020),
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.8,
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    Text(
                      'Tap anywhere to continue',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.45),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Particle {
  final double x; // 0..1 horizontal start
  final double speed; // fall speed factor
  final double size;
  final double sway;
  final double phase;
  final Color color;
  final bool rect;

  _Particle(this.x, this.speed, this.size, this.sway, this.phase, this.color,
      this.rect);

  factory _Particle.random(math.Random r) {
    const palette = [
      Color(0xFF27C0A8),
      Color(0xFFFFB020),
      Color(0xFFFF6B6B),
      Color(0xFF7DA7FF),
      Color(0xFFB388FF),
      Colors.white,
    ];
    return _Particle(
      r.nextDouble(),
      0.55 + r.nextDouble() * 0.9,
      4 + r.nextDouble() * 6,
      0.02 + r.nextDouble() * 0.05,
      r.nextDouble() * math.pi * 2,
      palette[r.nextInt(palette.length)],
      r.nextBool(),
    );
  }
}

class _ConfettiPainter extends CustomPainter {
  final List<_Particle> particles;
  final double t; // 0..1

  _ConfettiPainter(this.particles, this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (final p in particles) {
      final progress = (t * p.speed) % 1.0;
      final dy = progress * (size.height + 40) - 20;
      final dx =
          p.x * size.width + math.sin(progress * 10 + p.phase) * size.width * p.sway;
      final opacity = (1.0 - t).clamp(0.0, 1.0) * 0.95 + 0.05;
      paint.color = p.color.withValues(alpha: opacity);
      canvas.save();
      canvas.translate(dx, dy);
      canvas.rotate(progress * 6 + p.phase);
      if (p.rect) {
        canvas.drawRect(
            Rect.fromCenter(
                center: Offset.zero, width: p.size, height: p.size * 0.55),
            paint);
      } else {
        canvas.drawCircle(Offset.zero, p.size / 2, paint);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter oldDelegate) => oldDelegate.t != t;
}
