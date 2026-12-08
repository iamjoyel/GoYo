import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/explore_page.dart';
import 'package:flutter_app/services/pin_overlap.dart';
import 'package:flutter_app/widgets/under_sheet.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// Explore scrolled at 15 frames a second on a OnePlus Nord (1.0.4+53): every
/// frame drew the whole map under the list, hundreds of stacked pins included.
void main() {
  group('pins', () {
    List<(String, Offset)> top(List<(String, Offset)> pins,
            {Object Function((String, Offset))? look}) =>
        topmostPins(pins, at: (p) => p.$2, look: look ?? (_) => 0);

    test('of a stack, only the one on top is drawn', () {
      final stack = [
        for (var i = 0; i < 300; i++) ('$i', Offset(100 + i * 0.01, 100)),
      ];
      expect(top(stack).map((p) => p.$1), ['299'],
          reason: 'later pins are drawn over earlier ones');
    });

    test('pins that can be told apart by eye all stay, in order', () {
      final apart = [
        for (var i = 0; i < 5; i++) ('$i', Offset(i * kPinOverlap, 0)),
      ];
      expect(top(apart), apart);
    });

    test('a neighbour across a cell boundary still counts as covering', () {
      expect(
          top([('a', const Offset(9.9, 9.9)), ('b', const Offset(10.1, 10.1))])
              .map((p) => p.$1),
          ['b']);
    });

    test('a saved spot is never dropped for a plain one above it', () {
      final pins = [('saved', Offset.zero), ('plain', Offset.zero)];
      expect(top(pins, look: (p) => p.$1), pins);
    });

    test('off the map to the left is no special case', () {
      expect(top([('a', const Offset(-1, -1)), ('b', const Offset(1, 1))]),
          hasLength(1));
    });
  });

  group('panning chooses the pins again', () {
    LatLngBounds view(double south, double west) => LatLngBounds(
        LatLng(south, west), LatLng(south + 8, west + 8));

    test('not while the pins already drawn still reach', () {
      expect(pinsNeedRefresh(view(50, 0), view(50.9, 0.9)), isFalse);
    });

    test('once the view nears their edge, in every direction', () {
      for (final (lat, lon) in [(1.1, 0.0), (-1.1, 0.0), (0.0, 1.1), (0.0, -1.1)]) {
        expect(pinsNeedRefresh(view(50, 0), view(50 + lat, lon)), isTrue,
            reason: '$lat, $lon');
      }
    });

    test('and the first time', () {
      expect(pinsNeedRefresh(null, view(50, 0)), isTrue);
    });
  });

  testWidgets('what the sheet covers is not painted', (tester) async {
    final sheet = DraggableScrollableController();
    final slide = AnimationController(vsync: tester, value: 1);
    addTearDown(slide.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Stack(children: [
        Positioned.fill(
          child: UnderSheet(
            sheet: sheet,
            slide: slide,
            child: const ColoredBox(color: Colors.blue),
          ),
        ),
        DraggableScrollableSheet(
          controller: sheet,
          initialChildSize: 0.4,
          minChildSize: 0.2,
          maxChildSize: 1,
          builder: (_, scroll) => ListView(controller: scroll),
        ),
      ]),
    ));

    double shown() {
      final clip = find.descendant(
          of: find.byType(UnderSheet), matching: find.byType(ClipRect));
      return tester
          .widget<ClipRect>(clip)
          .clipper!
          .getClip(tester.getSize(clip))
          .bottom;
    }

    // 600 tall: the sheet's top edge, and a little more behind its corners.
    expect(shown(), inInclusiveRange(360, 400));

    sheet.jumpTo(1);
    await tester.pump();
    expect(shown(), lessThan(40), reason: 'the open list covers the map');

    sheet.jumpTo(0.2);
    await tester.pump();
    expect(shown(), inInclusiveRange(480, 520));

    slide.value = 0;
    expect(shown(), 600, reason: 'the sheet has not slid in yet');
  });

  testWidgets('what the sheet covers, as a share of the page, follows the '
      'sheet', (tester) async {
    final sheet = DraggableScrollableController();
    final slide = AnimationController(vsync: tester, value: 1);
    addTearDown(slide.dispose);
    final cover = SheetCover(sheet, slide);
    expect(cover.value, 0, reason: 'no sheet yet');
    await tester.pumpWidget(MaterialApp(
      home: Stack(children: [
        DraggableScrollableSheet(
          controller: sheet,
          initialChildSize: 0.4,
          minChildSize: 0.2,
          maxChildSize: 1,
          builder: (_, scroll) => ListView(controller: scroll),
        ),
      ]),
    ));
    expect(cover.value, closeTo(0.4, 1e-9));

    var told = 0;
    void heard() => told++;
    cover.addListener(heard);
    sheet.jumpTo(0.2);
    await tester.pump();
    expect(cover.value, closeTo(0.2, 1e-9));
    expect(told, greaterThan(0));

    slide.value = 0.9;
    expect(cover.value, closeTo(0.1, 1e-9), reason: 'still sliding in');
    slide.value = 0;
    expect(cover.value, 0, reason: 'the sheet has not slid in yet');
    cover.removeListener(heard);
  });

  test('moving the map rebuilds the pins, not the page', () {
    final s = File('lib/explore_page.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');
    final start = s.indexOf('void _onCameraChanged(');
    expect(start, isNonNegative);
    final body = s.substring(start, s.indexOf('\n  }\n', start));
    expect(body, isNot(contains('setState')),
        reason: 'it runs on every frame of a pan');
  });
}
