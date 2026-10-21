import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/login_page.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart'
    show AppleLogoPainter;

import 'support/contrast.dart';

/// The sign-in page is the brand dark in both themes: the one screen whose
/// page does not follow the theme. So everything drawn over it -- the phone's
/// own status bar, the frozen nav bar, the panel's edge -- is measured
/// against what is actually there, not against the theme's page. In light
/// mode the status bar drew dark icons on it and the nav bar sat over a strip
/// of it at ~1.1:1; in dark mode the panel met it at 1.06:1, no edge at all.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  tearDown(() => GoYo.dark = false);

  const phone = Size(412, 915);
  const tablet = Size(1024, 1366);
  const gestureBar = 24.0;

  /// The app-wide system bars, as main.dart declares them for the theme.
  SystemUiOverlayStyle themeBars(bool dark) => SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        statusBarBrightness: dark ? Brightness.dark : Brightness.light,
        systemNavigationBarColor: GoYo.ground,
        systemNavigationBarIconBrightness:
            dark ? Brightness.light : Brightness.dark,
      );

  /// The page as the shell hosts it: a tab of a Scaffold that extends its
  /// body under the floating nav bar. The bar is a stand-in with the real
  /// one's footprint (main.dart, which is locked): 66 high, capped at
  /// navBarMaxWidth, above a 12 dp margin or the gesture bar.
  Future<void> pumpLogin(WidgetTester tester,
      {required bool dark, Size size = phone}) async {
    GoYo.dark = dark;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: gestureBar);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: dark, systemBars: themeBars(dark)),
      home: Scaffold(
        extendBody: true,
        body: const LoginPage(),
        bottomNavigationBar: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints:
                const BoxConstraints(maxWidth: GoYoLayout.navBarMaxWidth),
            child: const SafeArea(
              minimum: EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: SizedBox(key: Key('nav_bar'), height: 66),
            ),
          ),
        ),
      ),
    ));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Finder panel() => find.byKey(const Key('login_panel'));

  BoxDecoration panelDecoration(WidgetTester tester) =>
      tester.widget<Container>(panel()).decoration! as BoxDecoration;

  /// What the nav bar's glass is laid over: the panel where the panel
  /// covers the bar, otherwise the brand dark the page is made of.
  Color behindNavBar(WidgetTester tester) {
    final bar = tester.getRect(find.byKey(const Key('nav_bar')));
    final covered = tester.getRect(panel()).expandToInclude(bar) ==
        tester.getRect(panel());
    return covered ? panelDecoration(tester).color! : GoYo.abyss;
  }

  for (final dark in [false, true]) {
    final theme = dark ? 'dark' : 'light';

    group('$theme theme', () {
      testWidgets('the status bar draws light icons on the brand dark',
          (tester) async {
        await pumpLogin(tester, dark: dark);

        // Where the framework looks for the status bar's style: the top
        // centre of the screen.
        final style = tester.binding.renderViews.first.debugLayer!
            .find<SystemUiOverlayStyle>(Offset(phone.width / 2, 12));
        expect(style, isNotNull);
        expect(style!.statusBarIconBrightness, Brightness.light,
            reason: 'Android reads the icon brightness');
        expect(style.statusBarBrightness, Brightness.dark,
            reason: "iOS reads the bar's own brightness, the opposite");
        // The system navigation bar sits on the panel, which does follow
        // the theme, so that half stays the theme's.
        expect(style.systemNavigationBarIconBrightness,
            themeBars(dark).systemNavigationBarIconBrightness);
        expect(style.systemNavigationBarColor,
            themeBars(dark).systemNavigationBarColor);
      });

      for (final size in [phone, tablet]) {
        final device = size == phone ? 'phone' : 'tablet';

        testWidgets('on a $device the panel runs under the nav bar to the '
            'bottom edge', (tester) async {
          await pumpLogin(tester, dark: dark, size: size);

          final sheet = tester.getRect(panel());
          final bar = tester.getRect(find.byKey(const Key('nav_bar')));
          expect(sheet.bottom, size.height);
          expect(sheet.left, lessThanOrEqualTo(bar.left));
          expect(sheet.right, greaterThanOrEqualTo(bar.right));
          // ...and nothing in it is hidden under the bar.
          expect(tester.getRect(find.text('Send feedback')).bottom,
              lessThanOrEqualTo(bar.top));
        });
      }

      testWidgets('the nav bar ink reads at 4.5:1 over what is behind it',
          (tester) async {
        await pumpLogin(tester, dark: dark);

        // The frozen bar is GoYo.card at 26% over whatever is behind it, and
        // its idle icons are GoYo.ink at 62% (main.dart, _LiquidGlassNavBar).
        final glass =
            over(GoYo.card.withValues(alpha: 0.26), behindNavBar(tester));
        final ink = over(GoYo.ink.withValues(alpha: 0.62), glass);
        final ratio = contrast(ink, glass);
        expect(ratio, greaterThanOrEqualTo(4.5),
            reason: 'In $theme mode the nav bar ink is '
                '${ratio.toStringAsFixed(2)}:1 on the sign-in page.');
      });

      testWidgets("the panel's top edge stands off the brand dark",
          (tester) async {
        await pumpLogin(tester, dark: dark);

        final deco = panelDecoration(tester);
        final top = (deco.border as Border?)?.top ?? BorderSide.none;
        final edge = top.style == BorderStyle.none
            ? deco.color!
            : over(top.color, deco.color!);
        // Not a control's boundary, so not the 3:1 one: a plane's edge. The
        // fill alone meets abyss at 1.06:1 in dark mode, which is no edge;
        // the hairline lifts it to about 1.5:1, the same order as the nav
        // bar's own rim on the same ground.
        final ratio = contrast(edge, GoYo.abyss);
        expect(ratio, greaterThanOrEqualTo(1.4),
            reason: 'In $theme mode the panel edge is '
                '${ratio.toStringAsFixed(2)}:1 on the brand dark.');
      });

      testWidgets('the theme switch says what it will do', (tester) async {
        await pumpLogin(tester, dark: dark);

        expect(
            find.bySemanticsLabel(
                dark ? 'Switch to light mode' : 'Switch to dark mode'),
            findsOneWidget);
        expect(find.bySemanticsLabel('Toggle dark theme'), findsNothing);
      });

      testWidgets("Google's button takes Google's own face for the theme",
          (tester) async {
        await pumpLogin(tester, dark: dark);

        final label = find.text('Continue with Google');
        final face = tester.widget<SoftSurface>(find
            .ancestor(of: label, matching: find.byType(SoftSurface))
            .first);
        // Google's light button: a white face. Its dark one: #131314 with
        // #E3E3E3 text -- a white slab on a dark panel was the brightest
        // thing on the screen.
        expect(face.color, dark ? const Color(0xFF131314) : Colors.white);
        expect(tester.widget<Text>(label).style!.color,
            dark ? const Color(0xFFE3E3E3) : GoYo.abyss);
      });

      testWidgets("on an iPhone Apple's button draws Apple's logo",
          (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await pumpLogin(tester, dark: dark);

        expect(find.text('Continue with Apple'), findsOneWidget);
        // A Material glyph standing in for Apple's mark is an App Review
        // finding (guideline 4.8 and the button guidelines).
        expect(find.byIcon(Icons.apple), findsNothing);
        expect(
            find.byWidgetPredicate((w) =>
                w is CustomPaint && w.painter is AppleLogoPainter),
            findsOneWidget);
        // Apple asks for the system font on its button.
        expect(
            tester.widget<Text>(find.text('Continue with Apple')).style!
                .fontFamily,
            'CupertinoSystemText');
        debugDefaultTargetPlatformOverride = null;
      });
    });
  }
}
