import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-level light/dark switch (not tied to a user account, so it works
/// without logging in). Persisted in SharedPreferences.
class ThemeController extends ValueNotifier<bool> {
  ThemeController._() : super(false);

  static final ThemeController instance = ThemeController._();

  static const _prefKey = 'goyo_dark_mode';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    value = prefs.getBool(_prefKey) ?? false;
    GoYo.dark = value;
  }

  Future<void> toggle() async {
    value = !value;
    GoYo.dark = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKey, value);
  }
}

/// GoYo brand palette — shared across all pages.
///
/// Brand colors (teal, navy, amber) are constant across themes; the surface
/// and text tokens below switch with [dark].
class GoYo {
  static bool dark = false;

  // Brand constants — identical in light and dark mode.
  static const Color navy = Color(0xFF0F1B3B);
  static const Color teal = Color(0xFF4EE2D6);
  static const Color tealDark = Color(0xFF17BBAE);
  static const Color amber = Color(0xFFFFB020);

  // Semantic, theme-aware tokens.
  /// Page background.
  static Color get bg => dark ? const Color(0xFF0B0E14) : const Color(0xFFF6F8FB);

  /// Card / sheet / elevated surface.
  static Color get card => dark ? const Color(0xFF161B28) : Colors.white;

  /// Hairline borders and dividers.
  static Color get line => dark ? const Color(0xFF272E41) : const Color(0xFFE8ECF2);

  /// Primary text ("ink"): navy in light mode, near-white in dark mode.
  static Color get ink => dark ? const Color(0xFFE8ECF5) : navy;

  /// Secondary text.
  static Color get textMuted =>
      dark ? const Color(0xFF97A0B5) : const Color(0xFF6E7787);

  /// Destructive actions (delete, log out, clear).
  static Color get danger =>
      dark ? const Color(0xFFF87171) : const Color(0xFFDC2626);

  /// Soft background behind destructive actions.
  static Color get dangerTint =>
      dark ? const Color(0xFF35191D) : const Color(0xFFFDECEC);

  static List<BoxShadow> get softShadow => [
        BoxShadow(
          color: dark
              ? Colors.black.withValues(alpha: 0.35)
              : navy.withValues(alpha: 0.06),
          blurRadius: 18,
          offset: const Offset(0, 6),
        ),
      ];
}
