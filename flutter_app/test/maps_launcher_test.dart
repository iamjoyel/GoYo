import 'package:flutter_app/services/maps_launcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher/url_launcher.dart';

/// A Navigate button that does nothing is worse than one that says it failed.
///
/// The saved-spot card gated its launch on `canLaunchUrl` and had no else
/// branch. On Android 11+ that call answers from the `<queries>` block in
/// AndroidManifest.xml rather than from what is installed, and GoYo declared
/// only PROCESS_TEXT — so the answer was false on a phone with Google Maps on
/// it, the `if` body never ran, and the button was inert and silent.
void main() {
  group('openInMaps', () {
    test('a false probe is not taken as a refusal', () async {
      // Exactly the Android 11+ false negative.
      final opened = <Uri>[];
      final modes = <LaunchMode>[];

      final ok = await openInMaps(
        mapsSearchUri(55.9486, -3.1999),
        probe: (_) async => false,
        open: (url, {mode = LaunchMode.platformDefault}) async {
          opened.add(url);
          modes.add(mode);
          return true;
        },
      );

      expect(ok, isTrue);
      expect(opened, hasLength(1),
          reason: 'the launch must still be attempted; refusing to try is '
              'what made the button do nothing at all');
      expect(modes.single, LaunchMode.platformDefault,
          reason: 'asking for an external application would be refused on the '
              'same undeclared-intent grounds that produced the false probe');
    });

    test('a true probe hands off to the real maps app', () async {
      final modes = <LaunchMode>[];
      final ok = await openInMaps(
        mapsSearchUri(55.9486, -3.1999),
        probe: (_) async => true,
        open: (url, {mode = LaunchMode.platformDefault}) async {
          modes.add(mode);
          return true;
        },
      );

      expect(ok, isTrue);
      expect(modes.single, LaunchMode.externalApplication,
          reason: 'when the intent IS declared, the map belongs in the maps '
              'app rather than an in-app browser tab');
    });

    test('a genuine failure is reported, not swallowed', () async {
      // The caller draws a snackbar off this. The spot sheet used to catch
      // everything and return void, so a real failure looked identical to a
      // successful hand-off.
      expect(
        await openInMaps(
          mapsSearchUri(0, 0),
          probe: (_) async => true,
          open: (url, {mode = LaunchMode.platformDefault}) async => false,
        ),
        isFalse,
      );

      expect(
        await openInMaps(
          mapsSearchUri(0, 0),
          probe: (_) async => throw Exception('no package manager'),
          open: (url, {mode = LaunchMode.platformDefault}) async => true,
        ),
        isFalse,
        reason: 'a throwing probe must not crash the button either',
      );
    });

    test('the coordinate survives into the link', () async {
      late Uri seen;
      await openInMaps(
        mapsSearchUri(55.9486, -3.1999),
        probe: (_) async => true,
        open: (url, {mode = LaunchMode.platformDefault}) async {
          seen = url;
          return true;
        },
      );

      expect(seen.queryParameters['query'], '55.9486,-3.1999');
      expect(seen.host, 'www.google.com');
    });
  });
}
