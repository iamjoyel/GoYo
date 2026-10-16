import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A page pushed as `const` can never restyle itself.
///
/// GoYo's colours are static getters on `GoYo` (app_theme.dart), so no widget
/// holds an `InheritedWidget` dependency on the theme and nothing can be
/// marked dirty from below. The only way a screen picks up a new palette is by
/// being rebuilt from above — and a `const` constructor defeats exactly that:
/// it returns the same canonicalised instance every time, so
/// `Element.updateChild` sees `child.widget == newWidget`, reuses the element
/// and never calls `build`.
///
/// The result is a screen frozen on the old palette until something unrelated
/// rebuilds it, which is precisely the "the theme button does nothing until I
/// change page" bug. It has been introduced twice already — see the comment
/// above `ExplorePage()` in main.dart, left by the first time.
///
/// So this reads the source and fails on a route builder that returns a const
/// widget, or one that returns a page built somewhere else. It is a blunt
/// rule, and deliberately so: the subtlety of the actual failure is the reason
/// it keeps coming back.
void main() {
  final lib = Directory('lib');

  Iterable<File> dartFiles() => lib
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'));

  /// Builders whose result genuinely cannot show a stale colour, with the
  /// reason. A page belongs here only if it paints nothing theme-dependent —
  /// which, since every GoYo page reads `GoYo.ground` at minimum, is rare.
  const allowedConstChildren = <String>{
    // action_popover's pageBuilder paints nothing at all; the popover itself
    // is built in transitionBuilder, which is not const.
    'SizedBox',
  };

  test('no page is pushed as const', () {
    final offenders = <String>[];

    // Any single-parameter arrow, not only one labelled `builder:` — what
    // MaterialPageRoute, PageRouteBuilder and showModalBottomSheet take, and
    // also a WidgetBuilder handed positionally to a helper that pushes it,
    // `_item(..., (_) => const PersonalInfoPage())`, which a `builder:` anchor
    // cannot see. Only the parameter count excludes anything: `pageBuilder:`,
    // `itemBuilder:` and the other multi-parameter builders are not matched. A
    // private page (`const _ChatScreen(...)`) counts as much as a public one.
    final constChild = RegExp(
      r'\(\s*[A-Za-z_][A-Za-z0-9_]*\s*\)\s*=>\s*const\s+(_?[A-Z][A-Za-z0-9_]*)',
      dotAll: true,
    );

    for (final file in dartFiles()) {
      final source = file.readAsStringSync();
      for (final m in constChild.allMatches(source)) {
        final widget = m.group(1)!;
        if (allowedConstChildren.contains(widget)) continue;
        // Line number from the offset, so the failure is clickable.
        final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
        offenders.add('${file.path}:$line  => const $widget(...)');
      }
    }

    expect(offenders, isEmpty,
        reason: 'A const page never rebuilds, so it keeps the palette it was '
            'built with. Drop the const. If this widget really cannot show a '
            'stale colour, add it to allowedConstChildren above with the '
            'reason.\n${offenders.join('\n')}');
  });

  test('no route builder returns a page built elsewhere', () {
    // The rule above reads the builder's own body, so a const page built
    // somewhere else and handed in slips straight past it. That is how four
    // account settings screens froze: `_item(..., const PersonalInfoPage())`
    // fed `builder: (context) => targetPage`. A builder that returns a
    // variable re-uses whatever instance it was given, const or not, so the
    // page has to be constructed inside the builder.
    final offenders = <String>[];

    // A single-parameter `builder:` whose body is a bare variable or field —
    // `page`, `widget.page!`, `page ?? Fallback()` — rather than a
    // constructor or a call.
    final returnsVariable = RegExp(
      r'builder:\s*\(\s*[A-Za-z_][A-Za-z0-9_]*\s*\)\s*=>\s*'
      r'((?:[a-z_][A-Za-z0-9_]*\.)*[a-z_][A-Za-z0-9_]*)'
      r'(?=\s*(?:[,);]|\?\?|!(?!=)))',
    );

    for (final file in dartFiles()) {
      final source = file.readAsStringSync();
      for (final m in returnsVariable.allMatches(source)) {
        final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
        offenders.add('${file.path}:$line  => ${m.group(1)}');
      }
    }

    expect(offenders, isEmpty,
        reason: 'These builders return a widget built outside them, so every '
            'push and every rebuild re-uses one instance, and a const one '
            'never restyles. Construct the page inside the builder; a helper '
            'that pushes pages should take a WidgetBuilder, not a Widget.\n'
            '${offenders.join('\n')}');
  });

  test('the app shell is hosted once, by MaterialApp', () {
    // MainScreen is the shell that owns the tab stack. main.dart hands it to
    // MaterialApp.home under the theme listener; pushing a second one onto the
    // Navigator puts the visible shell outside that listener, which is how the
    // theme bug survived a non-const fix the first time. There should be
    // exactly one construction site.
    final offenders = <String>[];

    for (final file in dartFiles()) {
      if (file.path.endsWith('main.dart')) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (RegExp(r'\bMainScreen\s*\(').hasMatch(lines[i])) {
          offenders.add('${file.path}:${i + 1}  ${lines[i].trim()}');
        }
      }
    }

    expect(offenders, isEmpty,
        reason: 'Only main.dart may construct MainScreen, as MaterialApp.home. '
            'To change what the shell shows after signing in or out, tell the '
            'existing shell (it already tracks auth in _checkAuth) rather than '
            'pushing a new one.\n${offenders.join('\n')}');
  });
}
