import 'package:flutter_app/services/telemetry_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Release builds are obfuscated, so `error.runtimeType` comes back as a
/// meaningless short name — production's crash list was 3,475 rows called
/// `_ta`, which groups every unrelated fault into one line. An exception's own
/// message keeps its type as a string literal, and literals survive
/// obfuscation, so that is the better source.
/// Private type (so the message path is reached) whose message has no usable
/// short prefix — the name must degrade to the type rather than to a sentence.
class _LongPrefixError {
  @override
  String toString() => '${'A' * 60}: detail';
}

void main() {
  String n(Object e) => TelemetryService.errorName(e);

  test('a readable runtime type is kept as-is', () {
    // These are meaningful already, and are what a debug build reports.
    expect(n(StateError('no element')), 'StateError');
    expect(n(ArgumentError('bad')), 'ArgumentError');
  });

  test('a private/obfuscated type falls back to the message prefix', () {
    // Exception('x').runtimeType is _Exception — useless on its own, and this
    // is the same shape obfuscation produces.
    expect(n(Exception('LatLng is not finite')), 'Exception');
  });

  test('a plain string error keeps String, not its first clause', () {
    // The trap: "Then this happened" looks like a class name by shape. Because
    // String is a perfectly good runtime type, the message is never consulted.
    expect(n('something went wrong'), 'String');
    expect(n('Then this happened: the map broke and it kept going'), 'String');
    expect(n('oops: it broke'), 'String');
  });

  test('an over-long prefix is rejected rather than used as a name', () {
    // Exception('x') always reads "Exception: x", so its prefix is never long.
    // A type whose whole message is a long clause exercises the branch.
    expect(n(_LongPrefixError()), '_LongPrefixError');
  });

  test('formatted exceptions keep a groupable name', () {
    // Two different messages of the same type must group together...
    expect(n(Exception('first problem')), n(Exception('second problem')));
    // ...while different types stay apart.
    expect(n(Exception('x')) == n(StateError('x')), isFalse);
  });
}
