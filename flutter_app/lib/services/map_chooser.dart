import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:map_launcher/map_launcher.dart';

import '../app_theme.dart';
import '../widgets/action_popover.dart';
import 'maps_launcher.dart';

/// Navigate's "Choose Application": directions to one point, in whichever
/// maps app the traveller uses.
///
/// Every Navigate button used to hand off to Google Maps. An iPhone without it
/// got a browser tab, and a Waze user had to copy the place across by hand.
/// This asks which apps are installed and offers those; the itinerary's
/// whole-route button is not one of its callers, because Apple Maps cannot
/// take a route with stops.

/// Finds the [apps] that can show directions to [destination]. Production
/// asks map_launcher; tests hand in a fake, so nothing reaches a platform
/// channel.
typedef MapDiscovery = Future<List<SupportedMap>> Function(
    LocationCoords destination, List<MapApp> apps);

/// What happened, so the caller's snack can tell the truth.
sealed class MapHandoff {
  const MapHandoff();
}

/// [appName] was asked to open, and accepted.
final class MapOpened extends MapHandoff {
  final String appName;
  const MapOpened(this.appName);
}

/// [appName] was chosen but did not open.
final class MapFailed extends MapHandoff {
  final String appName;
  const MapFailed(this.appName);
}

/// The traveller closed the list. Nothing opened, and nothing should be said.
final class MapCancelled extends MapHandoff {
  const MapCancelled();
}

/// The apps Navigate may offer, in the order they are listed.
///
/// iOS: Apple Maps, which is always there, and Google Maps when it is
/// installed. Android: the navigation apps travellers use, Google's first.
/// Every Android entry also needs its package under `<queries>` in
/// AndroidManifest.xml, and every iOS one bar Apple its scheme in Info.plist's
/// LSApplicationQueriesSchemes: an undeclared app reads as not installed.
List<MapApp> mapAppsFor(TargetPlatform platform) => switch (platform) {
      TargetPlatform.iOS => const [MapApp.apple, MapApp.google],
      _ => const [
          MapApp.google,
          MapApp.googleGo,
          MapApp.waze,
          MapApp.citymapper,
          MapApp.here,
          MapApp.osmand,
          MapApp.osmandplus,
          MapApp.magicEarth,
          MapApp.mapswithme,
          MapApp.petal,
          MapApp.tomtomgo,
          MapApp.mapyCz,
          MapApp.moovit,
          MapApp.yandexMaps,
          MapApp.yandexNavi,
          MapApp.doubleGis,
          MapApp.mappls,
        ],
    };

Future<List<SupportedMap>> _discover(
        LocationCoords destination, List<MapApp> apps) =>
    // No travel mode: each app opens on its own default rather than one
    // GoYo guessed for it.
    MapLauncher.directions(destination).getSupportedMaps(apps);

/// Offer the installed maps apps and open the chosen one with directions to
/// [latitude], [longitude], labelled [title].
///
/// - None installed: Google's directions link, which opens a browser. The
///   button never goes dead.
/// - One: it opens straight away, with no list to dismiss.
/// - Two or more: a popover unfolding from [anchorKey]'s widget.
///
/// [onChosen] runs once an app has been settled on and before it is asked to
/// open, so a caller can close its sheet and say "Opening Waze…". It does not
/// run on a cancel. [context] is not used after it, so closing the route
/// [context] belongs to is safe there.
///
/// [discover], [fallback] and [platform] are for tests.
///
/// A press while an earlier one is still deciding is a [MapCancelled]: on
/// the spot sheet each choice closes the sheet, and a second would close
/// the page under it too.
Future<MapHandoff> chooseAndNavigate(
  BuildContext context,
  double latitude,
  double longitude, {
  String? title,
  GlobalKey? anchorKey,
  void Function(String appName)? onChosen,
  MapDiscovery? discover,
  Future<bool> Function(Uri url)? fallback,
  TargetPlatform? platform,
}) async {
  if (_handingOff) return const MapCancelled();
  _handingOff = true;
  try {
    return await _chooseAndNavigate(context, latitude, longitude,
        title: title,
        anchorKey: anchorKey,
        onChosen: onChosen,
        discover: discover,
        fallback: fallback,
        platform: platform);
  } finally {
    _handingOff = false;
  }
}

bool _handingOff = false;

/// How long the installed-apps lookup may take before Navigate falls back to
/// the browser link. A platform-channel answer normally takes milliseconds.
const mapDiscoveryTimeout = Duration(seconds: 3);

/// How long a hand-off to the chosen app may take before it counts as failed.
/// A plugin call that never returned has hung this phone before (Nearby's
/// authorize, 674771f); without a bound it would hold the guard for good.
const mapLaunchTimeout = Duration(seconds: 10);

Future<MapHandoff> _chooseAndNavigate(
  BuildContext context,
  double latitude,
  double longitude, {
  String? title,
  GlobalKey? anchorKey,
  void Function(String appName)? onChosen,
  MapDiscovery? discover,
  Future<bool> Function(Uri url)? fallback,
  TargetPlatform? platform,
}) async {
  List<SupportedMap> installed;
  try {
    // Bounded, like the launch below: while this runs the double-press guard
    // is up for every Navigate in the app, so a lookup that never answered
    // would leave them all dead until the app was killed.
    final found = await (discover ?? _discover)(
      LocationCoords(latitude, longitude, title: title),
      mapAppsFor(platform ?? defaultTargetPlatform),
    ).timeout(mapDiscoveryTimeout);
    // Discovery also returns apps that are NOT installed but have a web
    // link. Opening one of those opens a browser, which is not what a list
    // of apps promises.
    installed = [for (final m in found) if (m.isInstalled) m];
  } catch (e) {
    // A failed lookup is not "nothing installed" as a fact, but the browser
    // link is still the honest way to keep the button working.
    debugPrint('Could not list maps apps: $e');
    installed = const [];
  }

  if (installed.isEmpty) {
    // "Maps", not "Google Maps": with no maps app installed this link opens
    // in a browser, and the snack must not name an app that isn't there.
    const name = 'Maps';
    onChosen?.call(name);
    final ok = await (fallback ?? openInMaps)(
        mapsDirectionsUri(latitude, longitude));
    return ok ? const MapOpened(name) : const MapFailed(name);
  }

  SupportedMap? picked;
  if (installed.length == 1) {
    picked = installed.single;
  } else {
    // The traveller may have left while the apps were being looked up.
    if (!context.mounted) return const MapCancelled();
    await ActionPopover.show(
      context: context,
      anchorKey: anchorKey,
      header: Text('Choose Application', style: GoYoType.heading),
      actions: [
        for (final m in installed)
          PopoverAction(
            icon: Icons.map_outlined,
            leading: _AppIcon(m.iconBytes),
            label: m.name,
            onSelected: () => picked = m,
          ),
      ],
    );
  }

  final choice = picked;
  if (choice == null) return const MapCancelled();
  onChosen?.call(choice.name);
  try {
    await choice.show().timeout(mapLaunchTimeout);
    return MapOpened(choice.name);
  } catch (e) {
    // MapLaunchException, or a PlatformException from the channel: either
    // way nothing opened, and the caller must not say it did.
    debugPrint('Could not open ${choice.name}: $e');
    return MapFailed(choice.name);
  }
}

/// The app's own icon, shaped like one on a home screen.
class _AppIcon extends StatelessWidget {
  final Uint8List bytes;
  const _AppIcon(this.bytes);

  @override
  Widget build(BuildContext context) {
    // A launcher icon's corner is about a quarter of its side; the chip
    // radius whole would round a glyph-sized icon into a circle.
    final radius = BorderRadius.circular(GoYoRadius.chip / 2);
    return DecoratedBox(
      // A hairline, because Google's and OsmAnd's icons are white and would
      // otherwise dissolve into the card.
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
          width: 0.5,
          // The theme's own hairline, so it follows the card in both themes.
          color: GoYo.lineStrong,
        ),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true),
      ),
    );
  }
}
