import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The theme switch is a press, and a press must answer on the frame it
/// happens — not after a round trip to disk.
void main() {
  final controller = ThemeController.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await controller.setMode(GoYoTheme.light);
  });

  tearDown(() async {
    // GoYo.dark is a global, so a test that leaves it flipped changes what
    // every later test renders.
    await controller.setMode(GoYoTheme.light);
  });

  test('the theme flips on the tap, not after the choice is written to disk',
      () async {
    expect(controller.value, isFalse, reason: 'setUp put us in light mode');

    // Deliberately not awaited: this is the frame the finger lifted on.
    final saved = controller.setMode(GoYoTheme.dark);

    expect(controller.value, isTrue,
        reason: 'The switch must resolve before the SharedPreferences write, '
            'or every toggle waits on disk I/O before anything moves.');
    expect(GoYo.dark, isTrue,
        reason: 'GoYo.dark is what every colour getter reads — it has to be '
            'true by the time the first rebuilt widget asks.');

    await saved;
    expect(controller.value, isTrue, reason: 'and it stays flipped');
  });

  test('the choice still reaches disk', () async {
    await controller.setMode(GoYoTheme.dark);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('goyo_theme_mode'), 'dark',
        reason: 'Responding early must not mean losing the preference.');
  });

  test('toggle moves between light and dark, leaving system behind', () async {
    await controller.setMode(GoYoTheme.system);
    await controller.toggle();
    expect(controller.mode, isNot(GoYoTheme.system),
        reason: 'Tapping a sun/moon plainly means "be this one".');
    expect([GoYoTheme.light, GoYoTheme.dark], contains(controller.mode));
  });

  testWidgets('a pushed page picks up the new palette while it is open',
      (tester) async {
    // The shape of the real bug: the theme listener sits above MaterialApp,
    // so a pushed route only restyles if its builder produces a NEW widget
    // each time it runs. A `const` builder returns the same canonicalised
    // instance, Element.updateChild reuses the element, and the page is stuck
    // on the palette it was born with — which is why the builder below is not
    // const, and why route_rebuild_test.dart fails the build if any builder
    // in lib/ is. This is that rule proved in behaviour.
    await controller.setMode(GoYoTheme.light);

    await tester.pumpWidget(
      ValueListenableBuilder<bool>(
        valueListenable: controller,
        builder: (context, dark, _) => MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => _PushedPage()),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    Color pushedBackground() => tester
        .widget<Material>(find.byKey(const ValueKey('pushed-surface')))
        .color!;

    final lightBackground = pushedBackground();

    await controller.setMode(GoYoTheme.dark);
    await tester.pumpAndSettle();

    expect(pushedBackground(), isNot(lightBackground),
        reason: 'The open page kept the palette it was built with. That is '
            'the bug: a screen frozen on the old theme until something else '
            'rebuilds it.');
  });
}

/// Const-constructible, the way every pushed GoYo page is. The point of the
/// test above is that the ROUTE must not take that const — the page being
/// const-able is fine, handing the same instance back on every rebuild is not.
class _PushedPage extends StatelessWidget {
  const _PushedPage();

  @override
  Widget build(BuildContext context) => Material(
        key: const ValueKey('pushed-surface'),
        color: GoYo.ground,
        child: const SizedBox.expand(),
      );
}
