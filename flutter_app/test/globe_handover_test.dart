import 'dart:ui';

import 'package:flutter_app/services/globe_handover.dart';
import 'package:flutter_app/widgets/globe_config.dart';
import 'package:flutter_test/flutter_test.dart';

/// The globe is reached by pinching on past the map's lowest zoom, so the
/// tracker decides from raw finger positions when a pinch has gone "past the
/// floor", how far, and whether letting go keeps the globe or puts it back.
void main() {
  // Two fingers either side of (200, 400), `half` px from the middle.
  PinchPastFloor start(double half) => PinchPastFloor()
    ..down(1, Offset(200 - half, 400))
    ..down(2, Offset(200 + half, 400));

  void place(PinchPastFloor p, double half, {bool atFloor = true}) {
    p.move(1, Offset(200 - half, 400), atFloor: atFloor);
    p.move(2, Offset(200 + half, 400), atFloor: atFloor);
  }

  test('one finger never engages', () {
    final p = PinchPastFloor()..down(1, const Offset(100, 100));
    for (var x = 100.0; x > 0; x -= 10) {
      p.move(1, Offset(x, 100), atFloor: true);
    }
    expect(p.progress, isNull);
    expect(p.engaged, isFalse);
    expect(p.up(1), HandoverEnd.none);
  });

  test('a pinch above the floor never engages', () {
    final p = start(100);
    for (final half in <double>[100.0, 80, 60, 40, 20]) {
      place(p, half, atFloor: false);
    }
    expect(p.progress, isNull);
    expect(p.up(1), HandoverEnd.none);
  });

  test('at the floor, nothing happens until the spread passes the threshold',
      () {
    final p = start(100);
    place(p, 100);
    place(p, 90); // ratio 0.90
    expect(p.progress, isNull);
    place(p, 86); // ratio 0.86, still above 0.85
    expect(p.progress, isNull);
    place(p, 84); // ratio 0.84
    expect(p.engaged, isTrue);
    expect(p.progress, closeTo((0.85 - 0.84) / (0.85 - 0.35), 1e-9));
  });

  test('progress runs linearly to 1 at pinchFull, and no further', () {
    final p = start(100);
    place(p, 100);
    place(p, 60); // ratio 0.6
    expect(p.progress, closeTo(0.5, 1e-9));
    place(p, GlobeConfig.pinchFull * 100);
    expect(p.progress, closeTo(1, 1e-9));
    place(p, 10);
    expect(p.progress, 1);
  });

  test('the reference spread is the one the floor was reached at', () {
    // The map is still zooming out for the first part of the pinch; only
    // what the fingers do after it stops counts as "past the floor".
    final p = start(150);
    place(p, 150, atFloor: false);
    place(p, 120, atFloor: false);
    place(p, 120); // floor reached at a spread of 240
    place(p, 110); // ratio 0.917
    expect(p.progress, isNull);
    place(p, 100); // ratio 0.833
    expect(p.engaged, isTrue);
  });

  test('letting go while still closing commits', () {
    final p = start(100);
    for (final half in <double>[100.0, 80, 75, 70]) {
      place(p, half);
    }
    expect(p.progress, closeTo(0.3, 1e-9));
    expect(p.up(1), HandoverEnd.commit);
    expect(p.progress, isNull, reason: 'the pinch is over');
    expect(p.up(2), HandoverEnd.none, reason: 'decided once, on the first lift');
  });

  test('opening back up before halfway cancels', () {
    final p = start(100);
    for (final half in <double>[100.0, 70, 75, 80, 84]) {
      place(p, half);
    }
    expect(p.engaged, isTrue);
    expect(p.up(2), HandoverEnd.cancel);
  });

  test('opened all the way back cancels', () {
    final p = start(100);
    for (final half in <double>[100.0, 70, 90, 100, 100, 100]) {
      place(p, half);
    }
    expect(p.progress, 0);
    expect(p.up(1), HandoverEnd.cancel);
  });

  test('past halfway commits whatever the direction', () {
    final p = start(100);
    for (final half in <double>[100.0, 50, 55, 58, 60]) {
      place(p, half);
    }
    expect(p.progress, closeTo(0.5, 1e-9));
    expect(p.up(1), HandoverEnd.commit);
  });

  test('a third finger is ignored', () {
    final p = start(100)..down(3, const Offset(200, 900));
    place(p, 100);
    p.move(3, const Offset(200, 401), atFloor: true);
    expect(p.progress, isNull);
    expect(p.up(3), HandoverEnd.none);
    place(p, 70);
    expect(p.progress, closeTo(0.3, 1e-9));
  });

  test('a cancelled pointer cancels an engaged pinch', () {
    final p = start(100);
    place(p, 100);
    place(p, 40);
    expect(p.cancel(1), HandoverEnd.cancel);
    expect(p.progress, isNull);
  });

  test('a non-finite position is ignored', () {
    final p = start(100);
    place(p, 100);
    place(p, 70);
    final before = p.progress;
    p.move(1, const Offset(double.nan, 400), atFloor: true);
    p.move(2, const Offset(double.infinity, 400), atFloor: true);
    expect(p.progress, before);
  });

  test('after one pinch ends, the next starts fresh', () {
    final p = start(100);
    place(p, 100);
    place(p, 40);
    expect(p.up(1), HandoverEnd.commit);
    p.up(2);
    p
      ..down(4, const Offset(100, 400))
      ..down(5, const Offset(300, 400));
    expect(p.progress, isNull);
    p.move(4, const Offset(100, 400), atFloor: true);
    p.move(5, const Offset(300, 400), atFloor: true);
    expect(p.progress, isNull, reason: 'a new reference, not the old one');
  });
}
