import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_app/widgets/support_identity.dart';

/// The two marks that say a conversation is GoYo's own.
///
/// They were pulled out of the chat page so that three screens -- the chat
/// header, the conversations inbox and the pinned row above Connect -- cannot
/// draw three slightly different badges, because a traveller tells us from
/// somebody wearing our name by recognising the same mark in all three. That
/// claim is the only reason the file exists, so these tests pin the parts of
/// it a second call site could quietly break: the wash the mark sits on, the
/// glyph growing with the circle rather than rattling inside it, and the
/// labelled badge refusing to change shape with a size.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  Future<void> pump(WidgetTester tester, Widget mark) => tester.pumpWidget(
        MaterialApp(home: Scaffold(body: Center(child: mark))),
      );

  testWidgets('the face sits on the accent wash soft.dart defines, not a copy',
      (tester) async {
    await pump(tester, const SupportAvatar());
    final circle = tester.widget<Container>(find.byType(Container));
    final box = circle.decoration! as BoxDecoration;
    expect(box.shape, BoxShape.circle);
    expect(box.color, softToneTint(SoftTone.accent),
        reason: 'read from soft.dart so the day the accent tone moves, the '
            'face moves with every accent pill beside it instead of '
            'becoming a near-miss of them');
  });

  testWidgets('the mark grows with the circle, at every size the three '
      'screens ask for', (tester) async {
    for (final diameter in <double>[24, 40, 64]) {
      await pump(tester, SupportAvatar(diameter: diameter));
      final mark = tester.widget<Image>(find.byType(Image));
      expect((mark.image as AssetImage).assetName,
          'assets/brand/goyo_mark.png');
      expect(mark.width, diameter * 0.55);
      expect(mark.height, diameter * 0.55);
      expect(tester.getSize(find.byType(Container).first),
          Size(diameter, diameter),
          reason: 'a fixed mark would rattle inside the big circle and crowd '
              'the small one: the same mark, not the same pixels');
    }
  });

  testWidgets('the mark is tinted here, not baked into the file',
      (tester) async {
    await pump(tester, const SupportAvatar());
    final mark = tester.widget<Image>(find.byType(Image));
    expect(mark.color, GoYo.accent);
    expect(mark.colorBlendMode, BlendMode.srcIn,
        reason: 'the file is pure white with the shape in its alpha, so '
            'without srcIn the avatar is a white blob on the wash -- and one '
            'asset has to answer to the light ground and the dark one');
  });

  testWidgets('the mark says nothing a screen reader has to hear',
      (tester) async {
    await pump(tester, const SupportAvatar());
    expect(tester.widget<Image>(find.byType(Image)).excludeFromSemantics, true,
        reason: 'every row this sits in names the sender in words beside it, '
            'so a mark that announced GoYo too would say it twice');
  });

  test('the mark is really bundled, at all three densities', () async {
    // The pubspec declares the folder, not the file, and the Nx/ variants
    // are picked up by density rather than listed -- so a mark that was
    // generated but never bundled would draw nothing on a phone while every
    // widget test above still passed, which is what this asks the bundle
    // itself about.
    //
    // Mutating this one needs care: `flutter test` reuses the asset bundle
    // it built last time, so deleting one of the three files and re-running
    // leaves the test passing on the stale copy. Touch pubspec.yaml to make
    // the bundle again and it fails as it should.
    for (final path in [
      'assets/brand/goyo_mark.png',
      'assets/brand/2.0x/goyo_mark.png',
      'assets/brand/3.0x/goyo_mark.png',
    ]) {
      final bytes = await rootBundle.load(path);
      expect(bytes.lengthInBytes, greaterThan(0), reason: '$path is missing');
    }
  });

  testWidgets('a bare tick takes the size it is given', (tester) async {
    await pump(tester, const SupportVerifiedBadge(size: GoYoIconSize.large));
    expect(tester.widget<Icon>(find.byIcon(Icons.verified_rounded)).size,
        GoYoIconSize.large);
    expect(find.byType(SoftPill), findsNothing,
        reason: 'no words to carry, so no pill: a row that already names us '
            'beside it would read the name twice');
  });

  testWidgets('the labelled badge is one pill whatever size is passed',
      (tester) async {
    // The gap SoftPill leaves after its own `icon` is one step tighter than
    // the one it leaves after a `leading` widget, so a size that chose
    // between them would have given the chat header's badge and a larger one
    // different inner spacing -- drift inside the very widget that exists to
    // stop it.
    final widths = <double>[];
    for (final size in <double>[GoYoIconSize.small, GoYoIconSize.large]) {
      await pump(
        tester,
        SupportVerifiedBadge(label: 'Official Support', size: size),
      );
      expect(find.byType(SoftPill), findsOneWidget);
      expect(tester.widget<Icon>(find.byIcon(Icons.verified_rounded)).size,
          GoYoIconSize.small,
          reason: "the pill draws its own tick, so the badge's `size` is the "
              'bare tick\'s alone');
      widths.add(tester.getSize(find.byType(SoftPill)).width);
    }
    expect(widths.first, widths.last);
  });
}
