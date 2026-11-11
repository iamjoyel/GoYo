import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// Handing a map off to the platform, in ONE place.
///
/// This existed three times and behaved three ways. The itinerary map launched
/// straight away and said so when it failed; the spot sheet asked
/// [canLaunchUrl] first and quietly fell back when the answer was no; the
/// saved-spot card asked first and had no fallback at all, so its Navigate
/// button did nothing whatsoever on a phone with Google Maps installed.
///
/// The difference between the three was not a decision anybody made. It is
/// what happens when the same six lines are written out three times.

/// A Google Maps search link for one coordinate.
Uri mapsSearchUri(double latitude, double longitude) => Uri.parse(
    'https://www.google.com/maps/search/?api=1&query=$latitude,$longitude');

/// A Google Maps directions link to one coordinate, from wherever the
/// traveller is. Navigate's last resort when no maps app is installed.
Uri mapsDirectionsUri(double latitude, double longitude) => Uri.parse(
    'https://www.google.com/maps/dir/?api=1&destination=$latitude,$longitude');

/// Open [url] in the device's maps app, reporting whether anything opened.
///
/// [canLaunchUrl] is asked first, because a true answer lets the link go to
/// the real Maps app rather than an in-app browser tab. But a FALSE answer is
/// not trusted, and that is the whole point of this function: on Android 11+
/// it is answered from the `<queries>` block in AndroidManifest.xml, so an
/// intent nobody remembered to declare reads as "unopenable" no matter what is
/// installed. Treating that as a refusal is what broke the Navigate button.
///
/// The return value matters: a caller that ignores it is back to a button that
/// might silently do nothing.
///
/// [probe] and [open] exist so a test can drive the false-negative case
/// without a platform channel; production passes neither.
Future<bool> openInMaps(
  Uri url, {
  Future<bool> Function(Uri url)? probe,
  Future<bool> Function(Uri url, {LaunchMode mode})? open,
}) async {
  final canOpen = probe ?? canLaunchUrl;
  final launch = open ?? launchUrl;
  try {
    final declared = await canOpen(url);
    return await launch(
      url,
      mode: declared
          ? LaunchMode.externalApplication
          // Nothing is declared for this scheme, so asking for an external
          // application would be refused on the same grounds. Let the platform
          // pick; a browser tab showing the map beats a button that does
          // nothing.
          : LaunchMode.platformDefault,
    );
  } catch (e) {
    debugPrint('Could not open maps: $e');
    return false;
  }
}
