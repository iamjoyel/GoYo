import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the traveller chose: follow the phone, or force one of the two.
enum GoYoTheme { system, light, dark }

/// Device-level theme choice (not tied to an account, so it works before
/// signing in). Persisted in SharedPreferences.
///
/// The value this notifier carries is the RESOLVED brightness — true meaning
/// dark — because that is what every widget wants. [mode] is the choice
/// behind it, and the two differ whenever the choice is `system`.
class ThemeController extends ValueNotifier<bool> {
  ThemeController._() : super(false);

  static final ThemeController instance = ThemeController._();

  /// Legacy key: a bare bool from when the only options were on and off.
  static const _prefKey = 'goyo_dark_mode';
  static const _modeKey = 'goyo_theme_mode';

  GoYoTheme _mode = GoYoTheme.system;
  GoYoTheme get mode => _mode;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_modeKey);
    if (saved != null) {
      _mode = GoYoTheme.values.firstWhere((m) => m.name == saved,
          orElse: () => GoYoTheme.system);
    } else if (prefs.containsKey(_prefKey)) {
      // Carry over a choice made before `system` existed, so nobody's phone
      // silently changes appearance on update.
      _mode = (prefs.getBool(_prefKey) ?? false)
          ? GoYoTheme.dark
          : GoYoTheme.light;
      await prefs.setString(_modeKey, _mode.name);
    }
    _resolve();
  }

  Future<void> setMode(GoYoTheme next) async {
    _mode = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modeKey, next.name);
    _resolve();
  }

  /// Kept so the existing one-tap switches still work: it flips between light
  /// and dark, leaving `system` behind, which is what tapping a sun/moon
  /// plainly means.
  Future<void> toggle() => setMode(value ? GoYoTheme.light : GoYoTheme.dark);

  /// Recompute the resolved brightness. Called on load, on a choice, and when
  /// the phone's own setting changes while `system` is selected.
  void _resolve() {
    final resolved = switch (_mode) {
      GoYoTheme.light => false,
      GoYoTheme.dark => true,
      GoYoTheme.system =>
        PlatformDispatcher.instance.platformBrightness == Brightness.dark,
    };
    GoYo.dark = resolved;
    value = resolved;          // notifies only when it actually changed
  }

  /// The phone's light/dark setting moved. Only matters under `system`.
  void systemBrightnessChanged() {
    if (_mode == GoYoTheme.system) _resolve();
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
