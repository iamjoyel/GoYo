/// The two marks that say a conversation is ours: the support face and the
/// verified badge.
///
/// They live together, and away from any one screen, because three places
/// draw them -- the chat header, a row in the conversations inbox and the
/// pinned row above Connect -- and a traveller tells us from somebody wearing
/// our name by recognising the same mark in all three. Drawn three times they
/// would drift, and a badge that looks slightly different on one screen is
/// worth nothing on any of them.
///
/// Both take a size, because those three places want the mark at three sizes
/// and a hard-coded one is how the second call site ends up with a copy.
library;

import 'package:flutter/material.dart';

import '../app_theme.dart';
import 'soft.dart';

/// GoYo's own face on a support conversation.
class SupportAvatar extends StatelessWidget {
  const SupportAvatar({super.key, this.diameter = 40});

  final double diameter;

  @override
  Widget build(BuildContext context) => Container(
        width: diameter,
        height: diameter,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          // The accent wash SoftPill puts behind an accent label, read from
          // soft.dart rather than restated, so the face and the badge beside
          // it cannot end up on two near-misses of the same tint.
          color: softToneTint(SoftTone.accent),
        ),
        // A glyph, not a picture: task C3 adds assets/brand/goyo_mark.png and
        // replaces this child with it. The brand mark is NOT drawn from
        // assets/icon/ in the meantime -- that folder is not declared in
        // pubspec.yaml, so it would load in no build while passing every test.
        child: Center(
          child: Icon(
            Icons.support_agent_rounded,
            size: diameter * 0.55,
            color: GoYo.accent,
          ),
        ),
      );
}

/// The verified mark: a bare tick, or the tick in a recessed pill when it is
/// carrying words.
///
/// The pill is a shape no message bubble has, which is what keeps the claim
/// legible as chrome; see the long note above `_header()` in
/// support_chat_page.dart for why the accessibility of that matters as much as
/// the look of it.
class SupportVerifiedBadge extends StatelessWidget {
  const SupportVerifiedBadge({
    super.key,
    this.label,
    this.size = GoYoIconSize.small,
  });

  /// The words beside the tick, which put it in a pill. Null draws the tick
  /// alone, for a row that already names us next to it.
  final String? label;

  /// The bare tick's size. It has no effect on the pill: [SoftPill] draws its
  /// own `icon` at [GoYoIconSize.small] and spaces it one step tighter than a
  /// `leading` widget, so letting a size through there would have given the
  /// chat header's badge and a larger one different inner gaps -- a
  /// difference nothing asked for, in the one widget whose whole purpose is
  /// that the mark looks the same everywhere.
  final double size;

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    if (label == null) {
      return Icon(Icons.verified_rounded, size: size, color: GoYo.accent);
    }
    return SoftPill(
      label: label,
      tone: SoftTone.accent,
      icon: Icons.verified_rounded,
    );
  }
}
