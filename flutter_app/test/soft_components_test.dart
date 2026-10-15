import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/widgets/soft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// The soft-depth components, under the app's real theme.
///
/// What is pinned here is behaviour a traveller feels rather than pixels:
/// a press shows before the finger lifts, a scroll never leaves a card sunk,
/// a busy button cannot be sent twice, and a state is never carried by depth
/// alone.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  tearDown(() => GoYo.dark = false);

  Widget host(Widget child, {bool dark = false}) {
    GoYo.dark = dark;
    return MaterialApp(
      theme: buildGoYoTheme(
        dark: dark,
        systemBars: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      ),
      home: Scaffold(body: Center(child: child)),
    );
  }

  List<BoxShadow> shadowsOf(WidgetTester tester, Finder surface) {
    final boxes = tester
        .widgetList<DecoratedBox>(
            find.descendant(of: surface, matching: find.byType(DecoratedBox)))
        .map((b) => b.decoration)
        .whereType<BoxDecoration>()
        .where((d) => d.color != null);
    return boxes.first.boxShadow ?? const [];
  }

  bool anyPressed(WidgetTester tester) => tester
      .widgetList<SoftSurface>(find.byType(SoftSurface))
      .any((s) => s.pressed);

  group('SoftSurface', () {
    for (final dark in [false, true]) {
      final mode = dark ? 'dark' : 'light';
      testWidgets('$mode: every tier paints', (tester) async {
        await tester.pumpWidget(host(
          const Column(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(width: 80, height: 40, child: SoftSurface(depth: GoYoDepth.inset)),
            SizedBox(width: 80, height: 40, child: SoftSurface(depth: GoYoDepth.inset, lite: true)),
            SizedBox(width: 80, height: 40, child: SoftSurface(depth: GoYoDepth.flat)),
            SizedBox(width: 80, height: 40, child: SoftSurface(depth: GoYoDepth.raised)),
            SizedBox(width: 80, height: 40, child: SoftSurface(depth: GoYoDepth.floating)),
          ]),
          dark: dark,
        ));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('flat and disabled surfaces promise nothing', (tester) async {
      await tester.pumpWidget(host(const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(key: Key('flat'), width: 80, height: 40,
              child: SoftSurface(depth: GoYoDepth.flat)),
          SizedBox(key: Key('off'), width: 80, height: 40,
              child: SoftSurface(enabled: false)),
          SizedBox(key: Key('raised'), width: 80, height: 40,
              child: SoftSurface()),
          SizedBox(key: Key('float'), width: 80, height: 40,
              child: SoftSurface(depth: GoYoDepth.floating)),
        ],
      )));
      expect(shadowsOf(tester, find.byKey(const Key('flat'))), isEmpty);
      expect(shadowsOf(tester, find.byKey(const Key('off'))), isEmpty);
      expect(shadowsOf(tester, find.byKey(const Key('raised'))), hasLength(2));
      expect(shadowsOf(tester, find.byKey(const Key('float'))), hasLength(1));
    });

    testWidgets('a const surface restyles when the theme flips', (tester) async {
      Color fill() => tester
          .widgetList<DecoratedBox>(find.descendant(
              of: find.byType(SoftSurface), matching: find.byType(DecoratedBox)))
          .map((b) => b.decoration)
          .whereType<BoxDecoration>()
          .firstWhere((d) => d.color != null)
          .color!;

      // A raised face is the ground, lifted by raisedLift (nothing in light
      // mode, a lighter face in dark).
      Color raisedFace() => Color.alphaBlend(GoYo.raisedLift, GoYo.ground);

      const surface = SizedBox(width: 80, height: 40, child: SoftSurface());
      await tester.pumpWidget(host(surface));
      expect(fill(), raisedFace());
      final light = fill();

      await tester.pumpWidget(host(surface, dark: true));
      await tester.pumpAndSettle();
      expect(fill(), isNot(light));
      expect(fill(), raisedFace());
    });

    testWidgets('inside a sheet, a raised card is made of the sheet',
        (tester) async {
      await tester.pumpWidget(host(const SizedBox(
        height: 200,
        child: SoftSheet(
          child: SizedBox(width: 80, height: 40, child: SoftSurface()),
        ),
      )));
      final card = find.descendant(
          of: find.byType(SoftGround), matching: find.byType(SoftSurface));
      final colour = tester
          .widgetList<DecoratedBox>(
              find.descendant(of: card, matching: find.byType(DecoratedBox)))
          .map((b) => b.decoration)
          .whereType<BoxDecoration>()
          .firstWhere((d) => d.color != null)
          .color;
      expect(colour, Color.alphaBlend(GoYo.raisedLift, GoYo.floatSurface));
    });
  });

  group('SoftPressable and SoftButton', () {
    testWidgets('the press shows before the finger lifts', (tester) async {
      var taps = 0;
      await tester.pumpWidget(host(
          SoftButton.primary(label: 'Save', onPressed: () => taps++)));
      final gesture =
          await tester.startGesture(tester.getCenter(find.text('Save')));
      await tester.pump(kPressTimeout + const Duration(milliseconds: 20));
      expect(anyPressed(tester), isTrue, reason: 'no feedback while held');
      expect(taps, 0);

      await gesture.up();
      await tester.pump();
      expect(taps, 1);
      await tester.pumpAndSettle();
      expect(anyPressed(tester), isFalse);
    });

    testWidgets('a fast tap is still visible', (tester) async {
      await tester.pumpWidget(
          host(SoftButton.secondary(label: 'Go', onPressed: () {})));
      await tester.tap(find.text('Go'));
      await tester.pump();
      expect(anyPressed(tester), isTrue,
          reason: 'a same-frame down and up must still show a press');
      await tester.pump(GoYoMotion.press + const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      expect(anyPressed(tester), isFalse);
    });

    testWidgets('scrolling a list never leaves a card pressed', (tester) async {
      GoYo.dark = false;
      await tester.pumpWidget(MaterialApp(
        theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
        home: Scaffold(
          body: ListView(
            children: [
              for (var i = 0; i < 20; i++)
                Padding(
                  padding: const EdgeInsets.all(GoYoSpace.lg),
                  child: SoftButton.secondary(label: 'Row $i', onPressed: () {}),
                ),
            ],
          ),
        ),
      ));
      final gesture =
          await tester.startGesture(tester.getCenter(find.text('Row 2')));
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(0, -12));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(kPressTimeout);
      expect(anyPressed(tester), isFalse);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(anyPressed(tester), isFalse);
    });

    testWidgets('a busy button keeps its size and cannot be sent twice',
        (tester) async {
      var taps = 0;
      Future<Size> sizeWith({required bool loading}) async {
        await tester.pumpWidget(host(SoftButton.primary(
          label: 'Build my trip',
          loading: loading,
          onPressed: () => taps++,
        )));
        return tester.getSize(find.byType(SoftButton));
      }

      final idle = await sizeWith(loading: false);
      final busy = await sizeWith(loading: true);
      expect(busy, idle);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.byType(SoftButton));
      await tester.pump();
      expect(taps, 0);
    });

    testWidgets('a disabled button offers no action to a screen reader',
        (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
          host(const SoftButton.primary(label: 'Save', onPressed: null)));
      expect(
        tester.getSemantics(find.bySemanticsLabel('Save')),
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
      handle.dispose();
    });

    testWidgets('a button sits in a bare Row and in a narrow box',
        (tester) async {
      // A Row gives its children unbounded width. The label inside the button
      // is Flexible, which only survives that because the button's own row is
      // min-sized with a loose fit — make either tight and every button beside
      // a title or a Spacer throws.
      await tester.pumpWidget(host(Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SoftButton.tertiary(label: 'Reset all', onPressed: () {}),
          SoftButton.secondary(
              label: 'Live location', icon: Icons.my_location_rounded, onPressed: () {}),
        ],
      )));
      expect(tester.takeException(), isNull);
      expect(find.text('Reset all'), findsOneWidget);
      expect(find.text('Live location'), findsOneWidget);

      // And where the room is short, a long label shortens instead of
      // overflowing the button.
      await tester.pumpWidget(host(SizedBox(
        width: 120,
        child: SoftButton.primary(
          label: 'Plan a trip with every one of these spots',
          icon: Icons.route_rounded,
          expand: true,
          onPressed: () {},
        ),
      )));
      expect(tester.takeException(), isNull);
    });

    testWidgets('keyboard focus draws a ring', (tester) async {
      await tester.pumpWidget(
          host(SoftButton.secondary(label: 'Next', onPressed: () {})));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final surface = tester.widget<SoftSurface>(find.byType(SoftSurface));
      expect(surface.ring, GoYo.accent);
    });
  });

  group('SoftChip and SoftSegmented', () {
    testWidgets('a selected chip says so three ways', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(host(
          SoftChip(label: 'Beach', selected: true, onTap: () {})));
      expect(
        tester.getSemantics(find.bySemanticsLabel('Beach')),
        isSemantics(isButton: true, hasSelectedState: true, isSelected: true),
      );
      final surface = tester.widget<SoftSurface>(find.byType(SoftSurface));
      expect(surface.selected, isTrue, reason: 'the recess and accent ring');
      final label = tester.widget<Text>(find.text('Beach'));
      expect(label.style?.color, GoYo.accent);
      handle.dispose();
    });

    testWidgets('a map chip presses into the map when selected', (tester) async {
      final handle = tester.ensureSemantics();
      Widget chip({required bool selected}) => SoftChip(
            label: 'Beach',
            floating: true,
            pressedIn: true,
            selected: selected,
            onTap: () {},
          );

      await tester.pumpWidget(host(chip(selected: false)));
      await tester.pumpAndSettle();
      final restingSize = tester.getSize(find.byType(SoftChip));
      expect(tester.widget<SoftMapPill>(find.byType(SoftMapPill)).pressedIn,
          isFalse);

      await tester.pumpWidget(host(chip(selected: true)));
      await tester.pumpAndSettle();

      final pill = tester.widget<SoftMapPill>(find.byType(SoftMapPill));
      expect(pill.pressedIn, isTrue);
      // The reference keeps every label in ink; the pressed look carries the
      // choice on screen, and a screen reader is told outright.
      expect(tester.widget<Text>(find.text('Beach')).style?.color, GoYo.ink);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Beach')),
        isSemantics(isButton: true, hasSelectedState: true, isSelected: true),
      );
      // Its own surface, not the page's recess, and no ring or hairline.
      expect(find.byType(SoftSurface), findsNothing);
      // Pressed in, not resized.
      expect(tester.getSize(find.byType(SoftChip)), restingSize);
      handle.dispose();
    });

    for (final dark in [false, true]) {
      testWidgets('${dark ? 'dark' : 'light'}: map chips render at rest, '
          'held and pressed in', (tester) async {
        await tester.pumpWidget(host(
          const Row(mainAxisSize: MainAxisSize.min, children: [
            SoftMapPill(pressedIn: false, child: SizedBox(width: 80, height: 40)),
            SoftMapPill(
                pressedIn: false,
                pressed: true,
                child: SizedBox(width: 80, height: 40)),
            SoftMapPill(pressedIn: true, child: SizedBox(width: 80, height: 40)),
            SoftMapPill(
                pressedIn: true,
                enabled: false,
                child: SizedBox(width: 80, height: 40)),
          ]),
          dark: dark,
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }

    test('the map chip is drawn to the reference values', () {
      for (final dark in [false, true]) {
        GoYo.dark = dark;
        final mode = dark ? 'dark' : 'light';
        // The resting face stays semi-opaque so the map shows through.
        expect(GoYo.mapChipSurface.a, lessThan(1), reason: mode);
        expect(GoYo.mapChipSurface.a, greaterThanOrEqualTo(0.7), reason: mode);

        // Pressed: a rim round a well. The well is the darker of the two and
        // darker than a resting face, so the button reads as gone in.
        expect(GoYo.mapChipWell.computeLuminance(),
            lessThan(GoYo.mapChipSurfacePressed.computeLuminance()),
            reason: '$mode: the well sits below its rim');
        expect(GoYo.mapChipWell.computeLuminance(),
            lessThan(GoYo.mapChipSurface.computeLuminance()),
            reason: '$mode: the pressed face is darker than a resting one');
        expect(GoYo.mapChipRimWidth, inInclusiveRange(2, 4), reason: mode);

        // Floating: a shade thrown to the lower right, a highlight to the
        // upper left.
        final rest = GoYo.mapChipShadow, down = GoYo.mapChipShadowPressed;
        expect(rest, hasLength(2));
        expect(rest[0].color.computeLuminance(), lessThan(0.05), reason: mode);
        expect(rest[0].offset.dx > 0 && rest[0].offset.dy > 0, isTrue,
            reason: '$mode: the drop falls to the lower right');
        expect(rest[1].color.computeLuminance(), greaterThan(0.9), reason: mode);
        expect(rest[1].offset.dx < 0 && rest[1].offset.dy < 0, isTrue,
            reason: '$mode: the highlight sits on the upper left');

        // Pressed in, both soften: tighter, fainter, closer.
        expect(down, hasLength(rest.length));
        for (var i = 0; i < rest.length; i++) {
          expect(down[i].blurRadius, lessThan(rest[i].blurRadius), reason: mode);
          expect(down[i].color.a, lessThan(rest[i].color.a), reason: mode);
          expect(down[i].offset.distance, lessThan(rest[i].offset.distance),
              reason: mode);
        }

        // The well, read as CSS inset: the rim above casts a shade along its
        // top edge (a downward offset), and its bottom edge catches light.
        final inner = GoYo.mapChipInnerShadows;
        expect(inner, hasLength(2));
        expect(inner[0].color.computeLuminance(), lessThan(0.05), reason: mode);
        expect(inner[0].offset.dy, greaterThan(0),
            reason: '$mode: shaded along the top of the well');
        expect(inner[1].color.computeLuminance(), greaterThan(0.9), reason: mode);
        expect(inner[1].offset.dy, lessThan(0),
            reason: '$mode: lit along the bottom of the well');
      }
      GoYo.dark = false;
    });

    testWidgets('a pressed map chip is a raised rim round a well shaded at the top',
        (tester) async {
      // Measured in pixels rather than trusted to the token values: the look
      // of this button has been reworked several times by hand.
      const pad = 24, w = 160, h = 40;
      final key = GlobalKey();
      await tester.pumpWidget(host(RepaintBoundary(
        key: key,
        child: Container(
          color: const Color(0xFF7F7F7F),
          padding: const EdgeInsets.all(pad * 1.0),
          child: const SoftMapPill(
            pressedIn: true,
            child: SizedBox(width: w * 1.0, height: h * 1.0),
          ),
        ),
      )));
      await tester.pumpAndSettle();

      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final width = boundary.size.width.round();
      final bytes = (await tester.runAsync(() async {
        final image = await boundary.toImage();
        return image.toByteData(format: ui.ImageByteFormat.rawRgba);
      }))!;
      double lum(int x, int y) {
        final i = ((pad + y) * width + (pad + x)) * 4;
        return 0.2126 * bytes.getUint8(i) +
            0.7152 * bytes.getUint8(i + 1) +
            0.0722 * bytes.getUint8(i + 2);
      }

      final rim = GoYo.mapChipRimWidth.round();
      final x = w ~/ 2;
      final rimTop = lum(x, rim - 1);
      final wellTop = lum(x, rim + 1);
      final wellCentre = lum(x, h ~/ 2);
      final wellBottom = lum(x, h - rim - 2);
      expect(rimTop, greaterThan(wellTop + 3),
          reason: 'the rim should stand out from the well as a border');
      expect(wellTop, lessThan(wellCentre - 2),
          reason: 'the rim should cast a shade along the top of the well');
      expect(wellBottom, greaterThan(wellTop + 2),
          reason: 'the bottom of the well should be lighter than its top');
    });

    testWidgets('a section header with an icon leads with it and stays a header',
        (tester) async {
      final handle = tester.ensureSemantics();
      var tapped = 0;
      await tester.pumpWidget(host(SizedBox(
        width: 360,
        child: SoftSectionHeader(
          title: 'Highlights',
          icon: Icons.auto_awesome_rounded,
          actionLabel: 'See all',
          onAction: () => tapped++,
        ),
      )));
      expect(find.byIcon(Icons.auto_awesome_rounded), findsOneWidget);
      expect(tester.getSemantics(find.bySemanticsLabel('Highlights')),
          isSemantics(isHeader: true));
      await tester.tap(find.text('See all'));
      await tester.pump(GoYoMotion.press);
      expect(tapped, 1);
      handle.dispose();
    });

    testWidgets('combined states render', (tester) async {
      await tester.pumpWidget(host(const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SoftChip(label: 'selected, disabled', selected: true, onTap: null),
          SoftChip(label: 'floating, selected', selected: true, floating: true, onTap: null),
        ],
      )));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a segment changes on tap', (tester) async {
      var chosen = 'day';
      await tester.pumpWidget(host(StatefulBuilder(
        builder: (context, setState) => SizedBox(
          width: 300,
          child: SoftSegmented<String>(
            segments: const [('day', 'Day 1'), ('two', 'Day 2')],
            selected: chosen,
            onChanged: (v) => setState(() => chosen = v),
          ),
        ),
      )));
      await tester.tap(find.text('Day 2'));
      await tester.pumpAndSettle();
      expect(chosen, 'two');
    });
  });

  group('SoftField', () {
    testWidgets('is still a TextField, with its error below and an icon',
        (tester) async {
      await tester.pumpWidget(host(const SizedBox(
        width: 300,
        child: SoftField(label: 'Email', errorText: 'That address has no @'),
      )));
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('That address has no @'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('That address has no @')).dy,
        greaterThan(tester.getBottomLeft(find.byType(TextField)).dy - 30),
      );
    });

    testWidgets('focused with an error shows the danger ring', (tester) async {
      await tester.pumpWidget(host(const SizedBox(
        width: 300,
        child: SoftField(hint: 'Name', errorText: 'Required'),
      )));
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final decoration = tester.widget<TextField>(find.byType(TextField)).decoration!;
      final ring = decoration.focusedErrorBorder! as SoftInsetBorder;
      expect(ring.borderSide.color, GoYo.danger);
      expect(ring.borderSide.width, 2);
    });

    testWidgets('the recess animates between states without throwing',
        (tester) async {
      await tester.pumpWidget(host(const SizedBox(
        width: 300,
        child: SoftField(hint: 'Where to?'),
      )));
      await tester.tap(find.byType(TextField));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('page structure', () {
    testWidgets('a toggle row flips from anywhere on the row, and says so',
        (tester) async {
      final handle = tester.ensureSemantics();
      var on = false;
      await tester.pumpWidget(host(StatefulBuilder(
        builder: (context, setState) => SizedBox(
          width: 360,
          child: SoftGroup(children: [
            SoftListRow.toggle(
              icon: Icons.vibration_rounded,
              title: 'Nearby spot alerts',
              subtitle: 'Vibrate near today\'s spots',
              value: on,
              onChanged: (v) => setState(() => on = v),
            ),
          ]),
        ),
      )));
      await tester.tap(find.text('Nearby spot alerts'));
      await tester.pumpAndSettle();
      expect(on, isTrue, reason: 'tapping the title flips the switch');
      expect(
        tester.getSemantics(find.byType(Switch)),
        isSemantics(hasToggledState: true, isToggled: true),
      );
      handle.dispose();
    });

    testWidgets('rows: a link has a chevron, information has none, a disabled '
        'row takes no taps', (tester) async {
      var opened = 0;
      await tester.pumpWidget(host(SizedBox(
        width: 360,
        child: SoftGroup(children: [
          SoftListRow(
            icon: Icons.person_rounded,
            title: 'Personal information',
            onTap: () => opened++,
          ),
          const SoftListRow(icon: Icons.info_rounded, title: 'Version 1.0.0'),
          SoftListRow(
            icon: Icons.layers_clear_rounded,
            title: 'Map cache',
            enabled: false,
            chevron: false,
            onTap: () => opened++,
          ),
        ]),
      )));
      expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
      // Three rows, two hairlines between them.
      await tester.tap(find.text('Map cache'));
      await tester.pump();
      expect(opened, 0);
      await tester.tap(find.text('Personal information'));
      await tester.pump();
      expect(opened, 1);
    });

    testWidgets('the header\'s back control leaves the page', (tester) async {
      GoYo.dark = false;
      await tester.pumpWidget(MaterialApp(
        theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const Scaffold(
                    body: SoftPageHeader(title: 'Account settings'),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Account settings'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Account settings'), findsNothing);
    });

    testWidgets('a quiet destructive button is red', (tester) async {
      await tester.pumpWidget(host(
          SoftButton.tertiary(label: 'Delete', danger: true, onPressed: () {})));
      expect(tester.widget<Text>(find.text('Delete')).style?.color, GoYo.danger);
    });
  });

  testWidgets('status and structure pieces render in both themes',
      (tester) async {
    for (final dark in [false, true]) {
      await tester.pumpWidget(host(
        SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SoftProgressBar(value: 0.4, semanticLabel: 'XP'),
              const SoftNotice.error(message: 'No connection'),
              const SoftNotice.success(message: 'Saved'),
              const SoftPill(label: 'Upcoming', tone: SoftTone.brass),
              const SoftIconTile(icon: Icons.route_rounded),
              const SoftSkeleton(height: 20),
              SoftSectionHeader(title: 'Highlights', actionLabel: 'See all', onAction: () {}),
              const SoftIconButton.back(),
              const SoftEmptyState(
                icon: Icons.bookmark_border_rounded,
                title: 'No saved spots yet',
                message: 'Tap the bookmark on any spot to keep it here.',
              ),
            ],
          ),
        ),
        dark: dark,
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('a notice is as tall as what it says, even on a whole page',
      (tester) async {
    // Home's failure card sits in a Center on an otherwise empty page, and a
    // tester's screenshot showed it as a pink slab from the top of the screen
    // to the nav bar, its words and button stranded at the top.
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(
      SoftNotice.error(
        icon: Icons.wifi_off_rounded,
        title: "You're offline",
        message: 'Connect to the internet and try again.',
        action: SoftButton.primary(
            label: 'Try again', compact: true, onPressed: () {}),
      ),
    ));
    await tester.pumpAndSettle();

    final height = tester.getSize(find.byType(SoftNotice)).height;
    expect(height, lessThan(300), reason: 'it filled the page: $height dp');
  });
}
