import 'dart:typed_data';

import 'package:flutter_app/services/photo_safety.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// The on-device photo safety check (owner request, 2026-11-27): the rule
/// that turns the model's scores into safe / uncertain / rejected (the same
/// numbers as backend/image_safety.py), the session cache, and a check that
/// cannot run, which says so instead of guessing. The model itself needs
/// TensorFlow Lite's native library, which a test host does not have; the
/// classifier is stood in for here (test/flutter_test_config.dart).
void main() {
  Map<String, double> s({
    double drawings = 0,
    double hentai = 0,
    double neutral = 0,
    double porn = 0,
    double sexy = 0,
  }) =>
      {
        'drawings': drawings,
        'hentai': hentai,
        'neutral': neutral,
        'porn': porn,
        'sexy': sexy,
      };

  test('the thresholds are the ones the server uses', () {
    // backend/image_safety.py carries the same four numbers; its own test
    // pins them there. Change both or neither.
    expect(PhotoSafety.rejectExplicit, 0.80);
    expect(PhotoSafety.uncertainExplicit, 0.35);
    expect(PhotoSafety.uncertainSexy, 0.85);
    expect(PhotoSafety.uncertainSexyExplicit, 0.20);
    expect(PhotoSafety.classes, ['drawings', 'hentai', 'neutral', 'porn', 'sexy']);
  });

  group('the verdict rule', () {
    final cases = <(Map<String, double>, SafetyVerdict)>[
      (s(neutral: 0.98, drawings: 0.02), SafetyVerdict.safe),
      (s(drawings: 0.9, neutral: 0.1), SafetyVerdict.safe),
      // Swimwear and beachwear read as "sexy": not blocked on that alone.
      (s(sexy: 0.97, neutral: 0.03), SafetyVerdict.safe),
      (s(sexy: 0.80, porn: 0.15, neutral: 0.05), SafetyVerdict.safe),
      (s(sexy: 0.86, porn: 0.10, hentai: 0.10), SafetyVerdict.uncertain),
      (s(porn: 0.35, neutral: 0.65), SafetyVerdict.uncertain),
      (s(porn: 0.20, hentai: 0.20, neutral: 0.6), SafetyVerdict.uncertain),
      (s(porn: 0.79, neutral: 0.21), SafetyVerdict.uncertain),
      (s(porn: 0.80, neutral: 0.20), SafetyVerdict.rejected),
      (s(porn: 0.50, hentai: 0.40, sexy: 0.10), SafetyVerdict.rejected),
      (s(hentai: 0.95, drawings: 0.05), SafetyVerdict.rejected),
    ];
    for (final (scores, expected) in cases) {
      test('$scores is ${expected.name}', () {
        expect(PhotoSafety.verdictFor(scores), expected);
      });
    }
  });

  Uint8List bytes(int seed) => Uint8List.fromList(List.generate(64, (i) => (i * seed) & 0xff));

  test('a check uses the model once per photo and keeps the answer', () async {
    var calls = 0;
    PhotoSafety.classifierOverride = (_) async {
      calls++;
      return [0, 0.1, 0.2, 0.6, 0.1];
    };
    final first = await PhotoSafety.check(bytes(3));
    final again = await PhotoSafety.check(bytes(3));
    expect(first.verdict, SafetyVerdict.uncertain);
    expect(again.verdict, SafetyVerdict.uncertain);
    expect(calls, 1, reason: 'the same photo is not judged twice in a session');
    expect(first.scores!['porn'], 0.6);
    expect(first.clientVerdict, 'uncertain');
  });

  test('a check that fails is unchecked, never a guess, and is tried again',
      () async {
    var calls = 0;
    PhotoSafety.classifierOverride = (_) async {
      calls++;
      throw StateError('no model');
    };
    final r = await PhotoSafety.check(bytes(5));
    expect(r.verdict, SafetyVerdict.unchecked);
    expect(r.scores, isNull);
    expect(r.clientVerdict, isNull);
    await PhotoSafety.check(bytes(5));
    expect(calls, 2, reason: 'an unchecked answer is not kept');
  });

  test('scores that are not an answer are unchecked', () async {
    PhotoSafety.classifierOverride = (_) async => [double.nan, 0, 1, 0, 0];
    expect((await PhotoSafety.check(bytes(7))).verdict, SafetyVerdict.unchecked);
    PhotoSafety.classifierOverride = (_) async => [0, 1];
    expect((await PhotoSafety.check(bytes(9))).verdict, SafetyVerdict.unchecked);
  });

  test('a profile or Connect picture: rejected and unsure are refused', () {
    expect(
        PhotoSafety.refusalForOwnPicture(
            const SafetyResult(SafetyVerdict.rejected)),
        PhotoSafety.refusedMessage);
    expect(
        PhotoSafety.refusalForOwnPicture(
            const SafetyResult(SafetyVerdict.uncertain)),
        PhotoSafety.unconfirmedMessage);
    expect(
        PhotoSafety.refusalForOwnPicture(const SafetyResult(SafetyVerdict.safe)),
        isNull);
    // The server checks it and decides: a broken model locks nobody out.
    expect(
        PhotoSafety.refusalForOwnPicture(
            const SafetyResult(SafetyVerdict.unchecked)),
        isNull);
  });

  test("the model's input is 224 x 224 RGB scaled to 0..1, upright", () {
    // A wide photo: red on the left half, blue on the right.
    final photo = img.Image(width: 400, height: 200);
    for (final p in photo) {
      if (p.x < 200) {
        p.setRgb(255, 0, 0);
      } else {
        p.setRgb(0, 0, 255);
      }
    }
    final input = PhotoSafety.inputFor(img.encodeJpg(photo, quality: 95))!;
    expect(input.length, 224 * 224 * 3);
    expect(input.every((v) => v >= 0 && v <= 1), isTrue);
    double at(int x, int y, int c) => input[(y * 224 + x) * 3 + c];
    expect(at(20, 112, 0), greaterThan(0.8), reason: 'left is red');
    expect(at(20, 112, 2), lessThan(0.2));
    expect(at(200, 112, 2), greaterThan(0.8), reason: 'right is blue');
  });

  test('bytes that are not an image have no input', () {
    expect(PhotoSafety.inputFor(Uint8List.fromList([1, 2, 3, 4])), isNull);
  });
}
