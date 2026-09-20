import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Counts are pluralised in one place (QA A-02, A-05).
///
/// `countLabel` has been right since the trip summary needed it, and the two
/// screens that count spots still built their own label with a hardcoded "s":
/// a traveller with one spot read "1 spots" on Explore and "1 saved spots" on
/// the itinerary header. The rule is easy to re-break by typing a label
/// inline, so this reads the sources rather than the pixels.
void main() {
  String source(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  /// A count interpolated straight into a plural noun: `${xs.length} spots`.
  final hardcoded = RegExp(r"\.length\}\s*(saved )?spots?'");

  for (final path in ['lib/explore_page.dart', 'lib/saved_page.dart']) {
    test('$path counts spots through countLabel', () {
      final match = hardcoded.firstMatch(source(path));
      expect(
        match?.group(0),
        isNull,
        reason: 'Use countLabel(n, \'spot\') — this reads "1 spots" for a '
            'traveller with one spot (QA A-02, A-05).',
      );
    });
  }
}
