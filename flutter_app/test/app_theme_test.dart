import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/contrast.dart';

/// `buildGoYoTheme` reaches every stock control in the app at once, so these
/// tests run the REAL theme rather than a bare `MaterialApp` — every other
/// widget test pumps its own, which is how a theme regression would otherwise
/// ship with a green suite.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  ThemeData themeFor(bool dark) {
    GoYo.dark = dark;
    return buildGoYoTheme(
      dark: dark,
      systemBars: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
    );
  }

  Widget app(bool dark, Widget home) =>
      MaterialApp(theme: themeFor(dark), home: home);

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';

    test('$mode: the nav bar inherits the same typography as before', () {
      // The frozen nav bar's label names only size, weight and colour, and
      // inherits family, height and tracking from bodyMedium. Build the theme
      // the way main.dart did before the redesign and compare.
      final before = GoogleFonts.interTextTheme(ThemeData(
        useMaterial3: true,
        brightness: dark ? Brightness.dark : Brightness.light,
        colorScheme: ColorScheme.fromSeed(
          seedColor: GoYo.verdigris,
          brightness: dark ? Brightness.dark : Brightness.light,
        ),
      ).textTheme).bodyMedium!;
      final after = themeFor(dark).textTheme.bodyMedium!;
      expect(after.fontFamily, before.fontFamily);
      expect(after.fontSize, before.fontSize);
      expect(after.height, before.height);
      expect(after.letterSpacing, before.letterSpacing);
      expect(after.fontWeight, before.fontWeight);
    });

    test('$mode: the theme leaves icons and field borders to their call sites',
        () {
      final theme = themeFor(dark);
      // A theme border beats a call site's `border:`; a theme fill lands on
      // every field that left `filled` null. Either would restyle ~45 fields.
      final input = theme.inputDecorationTheme;
      expect(input.filled, isFalse);
      expect(input.fillColor, isNull);
      expect(input.border, isNull);
      expect(input.enabledBorder, isNull);
      expect(input.focusedBorder, isNull);
      expect(input.errorBorder, isNull);
      // The frozen nav bar's icons inherit IconTheme opacity and shadows.
      expect(theme.iconTheme, ThemeData(useMaterial3: true,
              brightness: dark ? Brightness.dark : Brightness.light,
              colorScheme: theme.colorScheme)
          .iconTheme);
      // Material's own 40px; compact CTAs were laid out around it.
      expect(theme.filledButtonTheme.style?.minimumSize, isNull);
    });

    testWidgets('$mode: a themed button label is drawn in Inter',
        (tester) async {
      await tester.pumpWidget(app(
        dark,
        Scaffold(
          body: Center(
            child: FilledButton(onPressed: () {}, child: const Text('Save')),
          ),
        ),
      ));
      final style = DefaultTextStyle.of(tester.element(find.text('Save'))).style;
      expect(style.fontFamily, contains('Inter'));
      expect(style.fontWeight, FontWeight.w700);
    });

    testWidgets('$mode: a filled button lays out in an unconstrained row',
        (tester) async {
      await tester.pumpWidget(app(
        dark,
        Scaffold(
          body: Row(children: [
            FilledButton(onPressed: () {}, child: const Text('Go')),
            OutlinedButton(onPressed: () {}, child: const Text('Maybe')),
            TextButton(onPressed: () {}, child: const Text('Later')),
          ]),
        ),
      ));
      expect(tester.takeException(), isNull);
    });

    testWidgets('$mode: a snackbar with its own margin still shows',
        (tester) async {
      await tester.pumpWidget(app(
        dark,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  behavior: SnackBarBehavior.floating,
                  margin: EdgeInsets.all(16),
                  content: Text('Saved'),
                ),
              ),
              child: const Text('show'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('show'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));
      expect(tester.takeException(), isNull);
      expect(find.text('Saved'), findsOneWidget);
    });

    testWidgets('$mode: a two-action dialog fits a narrow phone',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(
        dark,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AlertDialog(
                  title: const Text('Delete this trip?'),
                  content: const Text('Your saved spots stay saved.'),
                  actions: [
                    TextButton(onPressed: () {}, child: const Text('Cancel')),
                    TextButton(onPressed: () {}, child: const Text('Delete')),
                  ],
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Delete'), findsOneWidget);
    });

    testWidgets('$mode: the date picker opens and can be read',
        (tester) async {
      late ThemeData theme;
      await tester.pumpWidget(app(
        dark,
        Scaffold(
          body: Builder(builder: (context) {
            theme = Theme.of(context);
            return TextButton(
              onPressed: () => showDatePicker(
                context: context,
                firstDate: DateTime(2026),
                lastDate: DateTime(2027),
                initialDate: DateTime(2026, 9, 14),
                builder: (context, child) =>
                    Theme(data: goYoPickerTheme(context), child: child!),
              ),
              child: const Text('pick'),
            );
          }),
        ),
      ));
      await tester.tap(find.text('pick'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // M3 paints the picker on surfaceContainerHigh, not on surface.
      final ratio = contrast(
          theme.colorScheme.onSurface, theme.colorScheme.surfaceContainerHigh);
      expect(ratio, greaterThanOrEqualTo(4.5));
    });
  }

  tearDown(() => GoYo.dark = false);
}
