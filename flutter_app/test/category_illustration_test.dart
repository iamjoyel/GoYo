import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/widgets/category_illustration.dart';
import 'package:flutter_test/flutter_test.dart';

/// Category drawings are keyed by strings the database owns, so the failure
/// to guard against is a mismatch nobody notices: a chip quietly losing its
/// art, or worse, a broken-image box.
void main() {
  test('the live category names all resolve to a drawing', () {
    // From /api/app/categories on 2026-12-06, name and icon_name as served.
    const live = {
      'Beach': 'beach',
      'Waterfall': 'waterfall',
      'Castle': 'castle',
      'Mountain peak': 'mountain_peak',
      'Church': 'church',
      'Museum': 'museum',
      'Historical landmark': 'historical_landmark',
      'Park': 'park',
      'Tourist attraction': 'tourist_attraction',
      'Bed & Food': 'bed_&_food',
      'Photo spot': 'photo_spot',
      'Movie spots': 'movie_spots',
      'River': 'river',
      'Lake': 'lake',
      'Bench': 'bench',
      'Activities': 'activities',
      'Cave': 'cave',
    };
    live.forEach((name, iconName) {
      expect(CategoryIllustration.resolve(iconName: iconName, name: name),
          isNotNull,
          reason: '$name ($iconName) has no drawing');
      // Home's chips carry only the name.
      expect(CategoryIllustration.resolve(name: name), isNotNull,
          reason: '$name by name alone has no drawing');
    });
  });

  test('slugs and aliases', () {
    expect(CategoryIllustration.slug('Bed & Food'), 'bed_and_food');
    expect(CategoryIllustration.slug('  Mountain peak '), 'mountain_peak');
    expect(CategoryIllustration.resolve(name: 'Mountain'), 'mountain_peak');
    expect(CategoryIllustration.resolve(name: 'Movie spot'), 'movie_spots');
  });

  test('an unknown category degrades instead of breaking', () {
    expect(CategoryIllustration.resolve(name: 'Zeppelin port'), isNull);
    expect(CategoryIllustration.has(name: 'Zeppelin port'), isFalse);
    // No drawing, but a glyph.
    expect(CategoryIllustration.resolve(name: 'City'), isNull);
    expect(CategoryIllustration.has(name: 'City'), isTrue);
  });

  test('every drawing ships at 1x, 2x and 3x', () {
    for (final key in CategoryIllustration.aspect.keys) {
      for (final dir in ['', '2.0x/', '3.0x/']) {
        final f = File('assets/categories/$dir$key.png');
        expect(f.existsSync(), isTrue, reason: 'missing ${f.path}');
      }
    }
  });

  testWidgets('it lays out at its final width before the image decodes',
      (tester) async {
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: CategoryIllustration(name: 'Bed & Food', size: 24)),
    ));
    final size = tester.getSize(find.byType(CategoryIllustration));
    expect(size.height, 24);
    expect(size.width, closeTo(24 * 1.94, 0.01));
  });

  testWidgets('an unknown category draws nothing', (tester) async {
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: CategoryIllustration(name: 'Zeppelin port')),
    ));
    expect(find.byType(Image), findsNothing);
    expect(find.byType(Icon), findsNothing);
  });
}
