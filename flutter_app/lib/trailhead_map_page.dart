import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_theme.dart';
import 'models/place_model.dart';
import 'models/trailhead.dart';
import 'services/location_access.dart';
import 'services/map_chooser.dart';
import 'services/tile_cache.dart';
import 'widgets/safe_map_camera.dart';
import 'widgets/soft.dart';

/// Whether the route map should keep listening for the traveller after its
/// first ask. Not only on a fix: under trees at the trailhead the first one
/// can time out (or come back coarse), and it was the end of the dot for the
/// whole walk, though stage 2 is exactly where it is wanted. Only a refusal,
/// location switched off, or a state Geolocator cannot name stops it.
bool followPositionAfter(LocationResult located) {
  if (located.ok) return true;
  return switch (located.denial) {
    LocationDenial.noFix ||
    LocationDenial.accuracyOff ||
    LocationDenial.approximateOnly =>
      true,
    _ => false,
  };
}

/// The route map behind "View Routes" and the card's thumbnail: the walk
/// from a trailhead to the spot, and the traveller on it once their position
/// is known. Pushed over the spot sheet, so Back lands on the card again.
class TrailheadMapPage extends StatefulWidget {
  const TrailheadMapPage({
    super.key,
    required this.place,
    required this.trailhead,
    this.positionStream,
    this.tileLayer,
    this.openMaps,
    this.discoverMaps,
  });

  final PlaceModel place;
  final Trailhead trailhead;

  /// Where the traveller is, as it changes. Production leaves it null: the
  /// page asks once through getLocation, so the permission flow stays the
  /// app's own, then follows Geolocator. Tests hand in their own.
  final Stream<LatLng>? positionStream;

  /// The map tiles. Production gets the itinerary map's OpenStreetMap layer;
  /// tests pass an empty widget so nothing reaches the network.
  final Widget? tileLayer;

  /// The browser fallback when no maps app is installed, `openInMaps`
  /// unless a test says otherwise.
  final Future<bool> Function(Uri url)? openMaps;

  /// How the installed maps apps are found; map_launcher unless a test says
  /// otherwise.
  final MapDiscovery? discoverMaps;

  /// The "You" marker, for tests to find.
  static const youKey = ValueKey('trailhead-map-you');

  @override
  State<TrailheadMapPage> createState() => _TrailheadMapPageState();
}

class _TrailheadMapPageState extends State<TrailheadMapPage> {
  final _map = MapController();
  StreamSubscription<LatLng>? _positions;

  /// Null until a real fix arrives: an unknown position is drawn as no dot,
  /// never as one at a default place (recurring bug shape 1).
  LatLng? _you;
  late HikingRoute? _route = widget.trailhead.primaryRoute;

  LatLng get _spot => LatLng(widget.place.latitude, widget.place.longitude);

  /// The location convention's blue, so "you" can never be mistaken for the
  /// accent route line it stands on.
  static const _youBlue = Color(0xFF2F7DF6);

  @override
  void initState() {
    super.initState();
    if (widget.positionStream != null) {
      _follow(widget.positionStream!);
    } else {
      _startLocation();
    }
  }

  /// One ask through the app's own flow. A refusal shows nothing and says
  /// nothing: the map is still worth having, and a snack on every visit
  /// would nag a traveller who has already said no. A slow first fix is not
  /// a refusal, so the page follows the stream anyway (see
  /// [followPositionAfter]).
  Future<void> _startLocation() async {
    final located = await getLocation();
    if (!mounted || !followPositionAfter(located)) return;
    final p = located.position;
    if (p != null) _show(LatLng(p.latitude, p.longitude));
    _follow(Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
      ),
    ).map((p) => LatLng(p.latitude, p.longitude)));
  }

  void _follow(Stream<LatLng> stream) {
    // A stream that errors (permission revoked mid-walk) keeps the last dot
    // rather than tearing the page down.
    _positions = stream.listen(_show, onError: (Object _) {});
  }

  void _show(LatLng p) {
    if (!mounted || !p.latitude.isFinite || !p.longitude.isFinite) return;
    setState(() => _you = p);
  }

  @override
  void dispose() {
    _positions?.cancel();
    _map.dispose();
    super.dispose();
  }

  List<LatLng> get _line => _route?.path ?? [widget.trailhead.point, _spot];

  /// The line's box, opened out to ~200 m when it has next to no extent:
  /// a zero-area box asks the camera for infinite zoom.
  LatLngBounds _bounds() {
    final pts = _line;
    var s = pts.first.latitude, n = s, w = pts.first.longitude, e = w;
    for (final p in pts) {
      s = math.min(s, p.latitude);
      n = math.max(n, p.latitude);
      w = math.min(w, p.longitude);
      e = math.max(e, p.longitude);
    }
    const minSpan = 0.002;
    if (n - s < minSpan) {
      final mid = (n + s) / 2;
      s = mid - minSpan / 2;
      n = mid + minSpan / 2;
    }
    if (e - w < minSpan) {
      final mid = (e + w) / 2;
      w = mid - minSpan / 2;
      e = mid + minSpan / 2;
    }
    return LatLngBounds(LatLng(s, w), LatLng(n, e));
  }

  CameraFit _fit() => CameraFit.bounds(
        bounds: _bounds(),
        // Clear of the back button above and the card below.
        padding: EdgeInsets.fromLTRB(
            48, MediaQuery.paddingOf(context).top + 80, 48, 300),
      );

  void _pick(HikingRoute r) {
    setState(() => _route = r);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _map.fitSafe(_fit(), fallbackCenter: _spot, fallbackZoom: 15);
    });
  }

  /// What the maps chooser unfolds from.
  final _navigateKey = GlobalKey();

  /// The same honest hand-off as the sheet's: the "Opening" message is
  /// replaced by the truth when nothing opened, and a cancel says nothing.
  Future<void> _navigate() async {
    final messenger = ScaffoldMessenger.of(context);
    final th = widget.trailhead;
    final result = await chooseAndNavigate(
      context,
      th.lat,
      th.lon,
      title: th.name,
      anchorKey: _navigateKey,
      discover: widget.discoverMaps,
      fallback: widget.openMaps,
      onChosen: (app) =>
          messenger.showSnackBar(SnackBar(content: Text('Opening $app…'))),
    );
    if (result is MapFailed) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Could not open Maps')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final th = widget.trailhead;

    // Same provider as Explore and the itinerary map on purpose: one tile
    // path means one User-Agent, one block check and one shared cache.
    final tiles = widget.tileLayer ??
        TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.goyonders.goyo',
          tileProvider: DiskCacheTileProvider(),
          evictErrorTileStrategy: EvictErrorTileStrategy.notVisible,
        );

    // Full-colour tiles in both themes, so the status bar sits on a pale map
    // whichever theme is on: dark icons in both, as on the itinerary map.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: GoYo.ground,
        body: Stack(
          children: [
            Positioned.fill(
              child: FlutterMap(
                mapController: _map,
                options: MapOptions(initialCameraFit: _fit()),
                children: [
                  // Full-colour tiles in both themes (no dark inversion).
                  tiles,
                  // OpenStreetMap tile-usage policy requires visible attribution.
                  RichAttributionWidget(
                    alignment: AttributionAlignment.bottomLeft,
                    attributions: [
                      TextSourceAttribution(
                        'OpenStreetMap contributors',
                        onTap: () => launchUrl(
                          Uri.parse('https://www.openstreetmap.org/copyright'),
                        ),
                      ),
                    ],
                  ),
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: _line,
                        strokeWidth: 5,
                        color: GoYo.accent,
                        // Dotted when there is no route: a straight line is
                        // the direction, not a path anyone checked.
                        pattern: _route == null
                            ? const StrokePattern.dotted()
                            : const StrokePattern.solid(),
                        borderStrokeWidth: _route == null ? 0 : 1.5,
                        borderColor: Colors.white.withValues(alpha: 0.8),
                      ),
                    ],
                  ),
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: th.point,
                        width: 36,
                        height: 36,
                        child: _startMarker(),
                      ),
                      Marker(
                        point: _spot,
                        width: 44,
                        height: 44,
                        alignment: Alignment.topCenter,
                        child: Icon( // ignore: soft-depth -- map art: the spot pin
                          Icons.location_on_rounded,
                          size: 44,
                          color: GoYo.abyss,
                          shadows: const [
                            Shadow(color: Colors.black38, blurRadius: 6, offset: Offset(0, 2)),
                          ],
                        ),
                      ),
                      if (_you != null)
                        Marker(
                          point: _you!,
                          width: 22,
                          height: 22,
                          child: _youMarker(),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            Positioned(
              top: MediaQuery.paddingOf(context).top + 10,
              left: 16,
              // Over the map: the floating surface.
              child: const SoftIconButton.back(floating: true),
            ),
            _card(th),
          ],
        ),
      ),
    );
  }

  Widget _card(Trailhead th) {
    final side = GoYoLayout.sideGutterOf(context,
        maxWidth: GoYoLayout.formMaxWidth, edge: 16);
    return Positioned(
      left: side,
      right: side,
      bottom: MediaQuery.paddingOf(context).bottom + 16,
      child: SoftSurface(
        depth: GoYoDepth.floating,
        padding: const EdgeInsets.all(GoYoSpace.lg),
        child: SoftGround(
          floating: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(th.name, style: GoYoType.strong, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (th.routes.length > 1) ...[
                const SizedBox(height: GoYoSpace.sm),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  child: Row(
                    children: [
                      for (final r in th.routes)
                        Padding(
                          padding: const EdgeInsets.only(right: GoYoSpace.sm),
                          child: SoftChip(
                            label: r.name,
                            icon: Icons.route_rounded,
                            selected: r.id == _route?.id,
                            onTap: () => _pick(r),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: GoYoSpace.sm),
              Text(trailheadDistanceLine(th, _spot, route: _route), style: GoYoType.subtle),
              const SizedBox(height: GoYoSpace.md),
              SoftButton.primary(
                key: _navigateKey,
                label: 'Navigate to Trailhead',
                icon: Icons.near_me_outlined,
                expand: true,
                onPressed: _navigate,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Where the walk starts: a flag in the route's colour, ringed white to
  /// lift it off the tiles. onCta on the accent is the pair
  /// palette_contrast_test measures as 'accent fill'.
  Widget _startMarker() => Container(
        decoration: BoxDecoration(
          color: GoYo.accent,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2.5),
          boxShadow: const [
            BoxShadow( // ignore: soft-depth -- map art: marker drop
                color: Colors.black38, blurRadius: 6, offset: Offset(0, 2)),
          ],
        ),
        child: Icon(Icons.flag_rounded, size: GoYoIconSize.small, color: GoYo.onCta),
      );

  Widget _youMarker() => Container(
        key: TrailheadMapPage.youKey,
        decoration: BoxDecoration(
          color: _youBlue,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: const [
            BoxShadow( // ignore: soft-depth -- map art: the position dot's drop
                color: Colors.black38, blurRadius: 6, offset: Offset(0, 2)),
          ],
        ),
      );
}
