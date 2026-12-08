import 'dart:math' as math;

import 'package:flutter_app/services/globe_handover.dart';
import 'package:flutter_app/widgets/globe_config.dart';
import 'package:flutter_test/flutter_test.dart';

/// The globe is reached by pinching on past the map's lowest zoom, so the
/// tracker reads, from raw finger positions, when a pinch has gone past the
/// floor, the zoom the fingers ask for there, and how they were moving when
/// they let go.
void main() {
  double log2(double x) => math.log(x) / math.ln2;

  // Two fingers either side of (200, 400), `half` px from the middle.
  PinchPastFloor start(double half) => PinchPastFloor()
    ..down(1, Offset(200 - half, 400))
    ..down(2, Offset(200 + half, 400));

  var clock = Duration.zero;
  void place(PinchPastFloor p, double half,
      {bool atFloor = true, Offset at = const Offset(200, 400)}) {
    clock += const Duration(milliseconds: 8);
    p.move(1, at - Offset(half, 0), atFloor: atFloor, time: clock);
    clock += const Duration(milliseconds: 8);
    p.move(2, at + Offset(half, 0), atFloor: atFloor, time: clock);
  }

  setUp(() => clock = Duration.zero);

  test('one finger never engages', () {
    final p = PinchPastFloor()..down(1, const Offset(100, 100));
    for (var x = 100.0; x > 0; x -= 10) {
      p.move(1, Offset(x, 100), atFloor: true);
    }
    expect(p.zoom, isNull);
    expect(p.engaged, isFalse);
    expect(p.up(1).engaged, isFalse);
  });

  test('a pinch above the floor never engages', () {
    final p = start(100);
    for (final half in <double>[100.0, 80, 60, 40, 20]) {
      place(p, half, atFloor: false);
    }
    expect(p.zoom, isNull);
    expect(p.up(1).engaged, isFalse);
  });

  test('at the floor, a wobble is not a pinch', () {
    final p = start(100);
    place(p, 100);
    place(p, 99); // zoom 3.986
    expect(p.zoom, isNull);
    place(p, 96); // zoom 3.941, past the engage line
    expect(p.engaged, isTrue);
    expect(GlobeConfig.pinchEngageZoom, inExclusiveRange(4 + log2(0.96), 4));
    expect(p.zoom, closeTo(4 + log2(0.96), 1e-12));
  });

  test('past the floor, the zoom is the map\'s own law, both ways', () {
    final p = start(100);
    place(p, 100);
    place(p, 50);
    expect(p.zoom, closeTo(3, 1e-12), reason: 'half the spread, a zoom out');
    place(p, 25);
    expect(p.zoom, closeTo(2, 1e-12));
    place(p, 120);
    expect(p.zoom, closeTo(4 + log2(1.2), 1e-12),
        reason: 'opened back past the floor: the map\'s again, still engaged');
    expect(p.engaged, isTrue);
  });

  test('the reference spread is the one the floor was reached at', () {
    // The map is still zooming out for the first part of the pinch; only
    // what the fingers do after it stops counts as past the floor.
    final p = start(150);
    place(p, 150, atFloor: false);
    place(p, 120, atFloor: false);
    place(p, 120); // floor reached at a spread of 240
    place(p, 60);
    expect(p.zoom, closeTo(3, 1e-12));
  });

  test('the focal point is midway between the fingers', () {
    final p = start(100);
    place(p, 100);
    place(p, 60, at: const Offset(180, 430));
    expect(p.focal, const Offset(180, 430));
  });

  test('letting go reports which way, and how fast, the zoom was going', () {
    final p = start(100);
    for (final half in <double>[100.0, 90, 80, 70, 60]) {
      place(p, half);
    }
    final closing = p.up(1);
    expect(closing.engaged, isTrue);
    expect(closing.cancelled, isFalse);
    expect(closing.zoomVelocity, lessThan(-1));
    expect(p.zoom, isNull, reason: 'the pinch is over');
    expect(p.up(2).engaged, isFalse, reason: 'decided once, on the first lift');

    final q = start(100);
    for (final half in <double>[100.0, 50, 52, 54, 56, 58, 60, 62, 64]) {
      place(q, half);
    }
    expect(q.up(2).zoomVelocity, greaterThan(1));
  });

  test('fingers held still before the lift are still', () {
    final p = start(100);
    place(p, 100);
    place(p, 60);
    for (var i = 0; i < 12; i++) {
      place(p, 60);
    }
    expect(p.up(1).zoomVelocity, closeTo(0, 1e-9));
  });

  test('without time stamps there is no speed, never a NaN', () {
    final p = PinchPastFloor()
      ..down(1, const Offset(100, 400))
      ..down(2, const Offset(300, 400))
      ..move(1, const Offset(100, 400), atFloor: true)
      ..move(1, const Offset(150, 400), atFloor: true);
    expect(p.up(1).zoomVelocity, 0);
  });

  test('a third finger is ignored', () {
    final p = start(100)..down(3, const Offset(200, 900));
    place(p, 100);
    p.move(3, const Offset(200, 401), atFloor: true);
    expect(p.zoom, isNull);
    expect(p.up(3).engaged, isFalse);
    place(p, 50);
    expect(p.zoom, closeTo(3, 1e-12));
  });

  test('a cancelled pointer reports a cancel', () {
    final p = start(100);
    place(p, 100);
    place(p, 40);
    final end = p.cancel(1);
    expect(end.engaged, isTrue);
    expect(end.cancelled, isTrue);
    expect(p.zoom, isNull);
  });

  test('a non-finite position is ignored', () {
    final p = start(100);
    place(p, 100);
    place(p, 70);
    final before = p.zoom;
    p.move(1, const Offset(double.nan, 400), atFloor: true);
    p.move(2, const Offset(double.infinity, 400), atFloor: true);
    expect(p.zoom, before);
  });

  test('after one pinch ends, the next starts fresh', () {
    final p = start(100);
    place(p, 100);
    place(p, 40);
    expect(p.up(1).engaged, isTrue);
    p.up(2);
    p
      ..down(4, const Offset(100, 400))
      ..down(5, const Offset(300, 400));
    expect(p.zoom, isNull);
    expect(p.engaged, isFalse);
    p.move(4, const Offset(100, 400), atFloor: true);
    p.move(5, const Offset(300, 400), atFloor: true);
    expect(p.zoom, isNull, reason: 'a new reference, not the old one');
  });
}
