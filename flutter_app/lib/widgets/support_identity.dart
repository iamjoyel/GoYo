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
        // GoYo's own pin, cut from the wordmark mask and tinted here, the
        // same way the Home header draws the wordmark (home_page.dart:980):
        // the file is pure white with the shape in its alpha, so one asset
        // answers to the light and the dark ground instead of two.
        //
        // It is decorative. Every place this avatar appears names the sender
        // in words beside it, and a mark that also announced "GoYo" would
        // have a screen reader say it twice.
        child: Center(
          child: Image.asset(
            'assets/brand/goyo_mark.png',
            width: diameter * 0.55,
            height: diameter * 0.55,
            color: GoYo.accent,
            colorBlendMode: BlendMode.srcIn,
            filterQuality: FilterQuality.medium,
            excludeFromSemantics: true,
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
