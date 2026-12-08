import 'package:flutter/material.dart';

import '../app_theme.dart';

/// The small illustration that marks a place category — a palm and a wave
/// for Beach, a clapperboard for Movie spots.
///
/// Categories come from the database, so a new one can arrive that has no
/// drawing yet. That must never look broken: an unknown category falls back
/// to a Material glyph where one fits, and to nothing at all otherwise — a
/// chip with only its words is fine, a chip with a missing-image box is not.
///
/// The drawings were extracted from the 2026-09 chip mockups; the source
/// PNGs baked their labels in, so only the art was kept and the words stay
/// real text, readable by a screen reader and by the dark theme.
class CategoryIllustration extends StatelessWidget {
  const CategoryIllustration({
    super.key,
    required this.name,
    this.iconName,
    this.size = GoYoIconSize.large,
  });

  /// The category's display name ("Mountain peak").
  final String name;

  /// The backend's `icon_name` ("mountain_peak"), preferred when present.
  final String? iconName;

  /// Height. The width follows the drawing's own proportions.
  final double size;

  /// Every drawing shipped under `assets/categories/`, with its width:height.
  ///
  /// The ratios are stated rather than discovered at load, so a chip is laid
  /// out at its final width on the first frame instead of growing sideways
  /// when the image decodes. `category_illustration_test` checks that every
  /// entry here has its 1x, 2x and 3x file.
  static const Map<String, double> aspect = {
    'activities': 1.42,
    'all': 0.85,
    'beach': 1.10,
    'bed_and_food': 1.94,
    'benches': 2.01,
    'castle': 0.93,
    'cave': 1.51,
    'church': 0.85,
    'historical_landmark': 1.18,
    'lake': 1.39,
    'mountain_peak': 1.43,
    'movie_spots': 1.00,
    'museum': 1.03,
    'park': 1.21,
    'photo_spot': 1.08,
    'river': 1.28,
    'tourist_attraction': 0.97,
    'waterfall': 1.08,
  };

  /// Spellings the app has actually met. Home's chips are free text from the
  /// home config, and an older seed used "Mountain" for what the live table
  /// calls "Mountain peak".
  static const Map<String, String> _aliases = {
    'mountain': 'mountain_peak',
    'mountains': 'mountain_peak',
    'waterfalls': 'waterfall',
    'movie_spot': 'movie_spots',
    'stay_and_food': 'bed_and_food',
    'bed_food': 'bed_and_food',
    'historical_landmarks': 'historical_landmark',
    'landmark': 'historical_landmark',
    'tourist_attractions': 'tourist_attraction',
    'photo_spots': 'photo_spot',
    'bench': 'benches',
    'activity': 'activities',
    'beaches': 'beach',
    'lakes': 'lake',
    'rivers': 'river',
    'parks': 'park',
    'museums': 'museum',
    'churches': 'church',
    'castles': 'castle',
    'caves': 'cave',
  };

  /// Glyphs for categories that have no drawing. Moved here from Home's chip
  /// row, which was the only place that had them.
  static const Map<String, IconData> _glyphs = {
    'city': Icons.location_city_rounded,
    'forest': Icons.forest_rounded,
    'desert': Icons.wb_sunny_rounded,
    'island': Icons.tsunami_rounded,
  };

  /// "Bed & Food" → `bed_and_food`, "Mountain peak" → `mountain_peak`.
  static String slug(String raw) => raw
      .toLowerCase()
      .trim()
      .replaceAll('&', 'and')
      .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');

  /// The drawing for a category, or null if there is none.
  static String? resolve({String? iconName, required String name}) {
    for (final candidate in [iconName, name]) {
      if (candidate == null || candidate.trim().isEmpty) continue;
      var s = slug(candidate);
      s = _aliases[s] ?? s;
      if (aspect.containsKey(s)) return s;
    }
    return null;
  }

  static IconData? _glyphFor(String name) => _glyphs[slug(name)];

  /// Whether this category will draw anything at all.
  static bool has({String? iconName, required String name}) =>
      resolve(iconName: iconName, name: name) != null || _glyphFor(name) != null;

  @override
  Widget build(BuildContext context) {
    final key = resolve(iconName: iconName, name: name);
    if (key != null) {
      return SizedBox(
        width: size * aspect[key]!,
        height: size,
        child: Image.asset(
          'assets/categories/$key.png',
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      );
    }
    final glyph = _glyphFor(name);
    if (glyph != null) {
      return Icon(glyph, size: GoYoIconSize.small, color: GoYo.accent);
    }
    return const SizedBox.shrink();
  }
}
