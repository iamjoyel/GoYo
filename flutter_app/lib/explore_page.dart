import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'api_config.dart';
import 'app_theme.dart';
import 'widgets/place_image.dart';
import 'widgets/category_illustration.dart';
import 'widgets/soft.dart';
import 'models/place_model.dart';
import 'models/itinerary_state.dart' show isStaleAreaResponse;
import 'services/api_cache.dart';
import 'services/app_sync.dart';
import 'services/saved_spots_store.dart';
import 'services/offline_visit_queue.dart';
import 'services/json_body.dart';
import 'services/location_access.dart';
import 'services/plurals.dart';
import 'services/tile_cache.dart';
import 'services/earth_tiles.dart' show kOsmTileUrl, kMapUserAgentPackage;
import 'services/earth_projection.dart' show EarthCamera, showsSpaceAlong;
import 'services/foreground_poller.dart';
import 'services/tab_refresh.dart';
import 'services/visit_photos.dart';
import 'widgets/place_sheet.dart';
import 'widgets/safe_map_camera.dart';
import 'widgets/under_sheet.dart';
import 'services/globe_assets.dart';
import 'services/globe_handover.dart';
import 'services/map_tile_watch.dart';
import 'services/place_clusters.dart';
import 'widgets/cluster_bubble.dart';
import 'widgets/globe_config.dart';
import 'widgets/earth_pins.dart' show EarthPin, kPinBox;
import 'widgets/pin_picture.dart';
import 'widgets/globe_controller.dart';
import 'widgets/globe_view.dart';
import 'widgets/slide_to_complete.dart' show showStandCloserPopup;

/// Parsed payload of GET /api/app/places/search — the spots contained in the
/// searched area, already sorted by the server (rating desc, distance to the
/// area centre as tiebreak).
class NearbySearchResult {
  final String label;
  final double? centerLat;
  final double? centerLon;
  final LatLngBounds? bounds;
  final List<PlaceModel> places;
  final Map<int, double> distances;

  NearbySearchResult({
    required this.label,
    required this.centerLat,
    required this.centerLon,
    required this.bounds,
    required this.places,
    required this.distances,
  });

  factory NearbySearchResult.fromJson(
      Map<String, dynamic> data, String fallbackLabel) {
    final results = (data['results'] as List? ?? []);
    final resolved = (data['resolved_location'] as Map?) ?? {};
    final label =
        (resolved['name'] ?? fallbackLabel).toString().split(',').first.trim();

    LatLngBounds? bounds;
    final bbox = resolved['bounding_box'] as Map?;
    if (bbox != null) {
      final south = (bbox['south'] as num?)?.toDouble();
      final north = (bbox['north'] as num?)?.toDouble();
      final west = (bbox['west'] as num?)?.toDouble();
      final east = (bbox['east'] as num?)?.toDouble();
      // Only accept a sane, non-degenerate box: fitting a zero-size or
      // non-finite bounds poisons the map camera with NaN coordinates.
      if (south != null && north != null && west != null && east != null &&
          south.isFinite && north.isFinite && west.isFinite && east.isFinite &&
          (north - south).abs() > 1e-6 && (east - west).abs() > 1e-6) {
        bounds = LatLngBounds(LatLng(south, west), LatLng(north, east));
      }
    }

    return NearbySearchResult(
      label: label.isNotEmpty ? label : fallbackLabel,
      centerLat: (resolved['latitude'] as num?)?.toDouble(),
      centerLon: (resolved['longitude'] as num?)?.toDouble(),
      bounds: bounds,
      places: results
          .map((r) => PlaceModel.fromJson(r as Map<String, dynamic>))
          .toList(),
      // Only results that actually carry a distance get an entry. Coercing a
      // missing one to 0 rendered a "0.0 mi" pill on the card -- telling the
      // traveller they are standing on a place the server never measured. No
      // entry means the pill is simply not drawn.
      //
      // The id is read defensively for the same reason: it used to be a hard
      // `as int` cast, and a string id threw a type error that the outer catch
      // reported to the user as "Location search failed. Check your
      // connection." when the connection was fine.
      distances: {
        for (final r in results)
          if ((r['id'] as num?) != null &&
              (r['distance']?['value'] as num?) != null)
            (r['id'] as num).toInt():
                (r['distance']['value'] as num).toDouble(),
      },
    );
  }
}

final RegExp _tokenSeparator = RegExp(r'[\s,\-/]+');

/// Token prefix search: the query is split into tokens and every query token
/// must be a prefix of at least one token of the place's name or one of its
/// category names. E.g. "edi cas" matches "Edinburgh Castle", and "water"
/// matches anything in the Waterfall category. Case-insensitive.
bool matchesTokenPrefixSearch(PlaceModel place, String query) {
  final trimmed = query.trim().toLowerCase();
  if (trimmed.isEmpty) return true;

  final queryTokens = trimmed.split(_tokenSeparator).where((t) => t.isNotEmpty);

  final placeTokens = <String>[
    ...place.placeName.toLowerCase().split(_tokenSeparator),
    ...?place.categories
        ?.expand((c) => c.name.toLowerCase().split(_tokenSeparator)),
  ].where((t) => t.isNotEmpty).toList();

  return queryTokens.every((qt) => placeTokens.any((pt) => pt.startsWith(qt)));
}

/// The server's typo-tolerant answer (`GET /api/app/places/fuzzy`): the query
/// it answered and each matching spot's score, higher being closer.
///
/// The prefix match above finds nothing for one slip -- "musuem", "calton
/// hlil" -- and an empty list reads as "GoYo has nothing here". The server
/// forgives the slip. It answers only after a pause in typing, so it refines
/// the list rather than gating it; see [matchesSearch].
class SearchRanks {
  const SearchRanks(this.query, this.scores);

  factory SearchRanks.fromJson(Map<String, dynamic> data) {
    final scores = <int, double>{};
    for (final r in (data['results'] as List? ?? const [])) {
      if (r is! Map) continue;
      // Read defensively: a hard `as int` cast once turned a string id into
      // "Location search failed" (see NearbySearchResult).
      final id = int.tryParse('${r['id']}');
      final score = (r['score'] as num?)?.toDouble();
      if (id != null && score != null) scores[id] = score;
    }
    return SearchRanks((data['query'] ?? '').toString(), scores);
  }

  final String query;
  final Map<int, double> scores;
}

/// Whether [place] belongs in the results for [query].
///
/// The local prefix match always counts, so the list keeps up with every
/// keystroke and a search that could not reach the server still filters
/// instead of reporting that nothing matches. The server's answer, once it
/// has answered THIS query, adds what only it can find -- the typos. It never
/// removes: a capped or differently tokenised answer must not hide a spot
/// that plainly matches what was typed.
bool matchesSearch(PlaceModel place, String query, SearchRanks? ranks) {
  if (query.trim().isEmpty) return true;
  if (matchesTokenPrefixSearch(place, query)) return true;
  return ranks != null &&
      !isStaleAreaResponse(ranks.query, query) &&
      ranks.scores.containsKey(place.id);
}

/// The list's order: spots the last answer scored, best first -- kept while a
/// newer answer is on its way, so the list does not reshuffle on every
/// keystroke -- then the order it always had, rating and then review count.
int compareSearchOrder(PlaceModel a, PlaceModel b, SearchRanks? ranks) {
  final sa = ranks?.scores[a.id];
  final sb = ranks?.scores[b.id];
  if (sa != null || sb != null) {
    if (sa == null) return 1;
    if (sb == null) return -1;
    final byScore = sb.compareTo(sa);
    if (byScore != 0) return byScore;
  }
  final byRating = b.rating.compareTo(a.rating);
  if (byRating != 0) return byRating;
  return b.numRatings.compareTo(a.numRatings);
}

/// Whether the map has moved far enough from [drawn], the view its pins were
/// last chosen for, to choose again. They reach a quarter of a screen past
/// that view (see `_nodesInView`), so half of that is still in hand.
bool pinsNeedRefresh(LatLngBounds? drawn, LatLngBounds now) {
  if (drawn == null) return true;
  final lat = (drawn.north - drawn.south) * 0.125;
  final lon = (drawn.east - drawn.west) * 0.125;
  return now.north > drawn.north + lat ||
      now.south < drawn.south - lat ||
      now.east > drawn.east + lon ||
      now.west < drawn.west - lon;
}

/// Where a tap on [node]'s bubble flies the map: its places framed in
/// [camera]'s view inside [padding], as fit-all frames spots, but never
/// short of [ClusterNode.splitZoom].
///
/// At least that zoom, because there the bubble is two or more markers, so
/// a tap always reveals something. A fit that stopped short would land on
/// the same bubble, and a second tap would fly nowhere. When the places
/// are spread wider than the view at that zoom, it still centres them in
/// the padded band, and some are a pan away: the rule supercluster maps
/// use.
///
/// Anything the fit can't make finite flies to the bubble itself, at the
/// zoom where it splits.
({LatLng centre, double zoom}) clusterFlightTarget(
    ClusterNode node, MapCamera camera, EdgeInsets padding) {
  return _framed(
    LatLngBounds(LatLng(node.south, node.west), LatLng(node.north, node.east)),
    camera,
    padding,
    least: node.splitZoom.clamp(kClusterFloor, kClusterTop).toDouble(),
    most: kClusterTop.toDouble(),
    otherwise: LatLng(node.lat, node.lon),
  );
}

/// Where a tap on [pins], which lie on each other, flies the map: just far
/// enough in that the closest two stand a pin's width apart, so what is
/// around them stays in view. Never so far that they leave the view inside
/// [padding], where a second tap goes on, but always a whole zoom, so a tap
/// is seen to do something, and never past the map's closest zoom.
({LatLng centre, double zoom}) pileFlightTarget(
    List<ClusterNode> pins, MapCamera camera, EdgeInsets padding) {
  var closest = double.infinity;
  for (var i = 0; i < pins.length; i++) {
    for (var j = 0; j < i; j++) {
      closest = math.min(closest,
          Offset(pins[i].x - pins[j].x, pins[i].y - pins[j].y).distance);
    }
  }
  // Spots on one point never come apart: that is infinitely far in, and the
  // closest zoom is as near as it gets.
  final apart = math.log(kPinBox.width / (256 * closest)) / math.ln2;
  final least = math.min(camera.zoom + 1, kClusterTop.toDouble());
  return _framed(
    LatLngBounds.fromPoints([for (final n in pins) LatLng(n.lat, n.lon)]),
    camera,
    padding,
    least: least,
    most: apart.clamp(least, kClusterTop.toDouble()).toDouble(),
    otherwise: LatLng(pins.first.lat, pins.first.lon),
  );
}

/// [bounds] framed in [camera]'s view inside [padding], no further out than
/// [least] and no further in than [most].
({LatLng centre, double zoom}) _framed(
  LatLngBounds bounds,
  MapCamera camera,
  EdgeInsets padding, {
  required double least,
  required double most,
  required LatLng otherwise,
}) {
  final fit = CameraFit.bounds(
    bounds: bounds,
    padding: padding,
    // The fit's own clamp, so a zoom held at either end is still centred
    // inside the padding, not on the whole screen under the sheet.
    minZoom: least,
    maxZoom: most,
  ).fit(camera);
  final centre = fit.center;
  // A NaN fails every comparison, so it is caught here, before any.
  if (!fit.zoom.isFinite ||
      !centre.latitude.isFinite ||
      !centre.longitude.isFinite) {
    return (centre: otherwise, zoom: least);
  }
  return (centre: centre, zoom: fit.zoom);
}

/// Every place's pin in a view, each beside the node it stands for, and the
/// index that knows which bubble it came out of.
typedef _PinLayer = ({
  List<Marker> markers,
  List<ClusterNode> nodes,
  PlaceClusterIndex? index,
});

/// A spot card's photo. The card is this plus its title strip.
const double kSpotCardPhotoHeight = 190;

/// The places sheet's grabber and "Top Places to Visit" row, at normal text.
/// Measured from a 360 x 640 dp dump: the header runs y 273-344.
const double kSheetHeaderHeight = 71;

/// The floating nav bar's height and the margin it keeps, above whatever the
/// system reserves for gestures.
const double kFloatingNavBarRoom = 78;

/// How much of a screen [screenHeight] tall the places sheet takes at rest.
///
/// It used to be a flat 0.4. On a 411 x 914 dp phone that leaves the first
/// card clear of the floating nav bar by 16 dp; on a 360 x 640 one the same
/// fraction is 110 dp less room, and the card's name sat behind the bar with
/// only its category chip showing (QA A-12). What the card needs is the room
/// the header, the card and the bar actually take, which does not shrink with
/// the screen -- on a tall phone that still comes to 0.4.
///
/// [barClearance] is the room the floating bar keeps at the bottom, and
/// [textScaleFactor] grows the header estimate with the traveller's text size.
double placesSheetRestSize({
  required double screenHeight,
  required double barClearance,
  double textScaleFactor = 1.0,
}) {
  if (screenHeight <= 0) return 0.4;
  final needed = barClearance +
      kSheetHeaderHeight * textScaleFactor +
      kSpotCardPhotoHeight +
      GoYoSpace.lg;
  return (needed / screenHeight).clamp(0.4, 0.62);
}

/// Where a hold on Explore's nav-bar tab moves the places sheet: down to
/// [rest] when it is pulled up past it, so the map shows above the list
/// again. A sheet at rest, or tucked lower to show more map, stays put (null).
double? exploreSheetTargetAfterHold(double current, double rest) =>
    current > rest + 0.001 ? rest : null;

/// [items] split into rows of [columns], the last row holding the remainder.
/// Fewer than one column is treated as one.
List<List<T>> spotRows<T>(List<T> items, int columns) {
  final perRow = columns < 1 ? 1 : columns;
  return [
    for (var start = 0; start < items.length; start += perRow)
      items.sublist(
          start, start + perRow > items.length ? items.length : start + perRow),
  ];
}

class ExplorePage extends StatefulWidget {
  /// Whether Explore is on screen. It lives in the tab stack and is never
  /// disposed, so without this its refresh ran on every other tab (QA A-09).
  final bool active;

  const ExplorePage({super.key, this.active = true});

  @override
  State<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends State<ExplorePage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final MapController _mapController = MapController();
  final DraggableScrollableController _sheetController =
      DraggableScrollableController();

  late final AnimationController _slideController;
  late final Animation<double> _slideAnimation;

  /// How much of the page the list covers, as it moves: the globe's credit
  /// sits just above it.
  late final SheetCover _sheetCover =
      SheetCover(_sheetController, _slideAnimation);
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  /// The latest typo-tolerant answer for the search text, and the pause in
  /// typing that triggers the next. Null when the field is empty.
  SearchRanks? _searchRanks;
  Timer? _searchDebounce;
  /// The typo-tolerant request for the text on screen could not be answered,
  /// so "no match" would only be true of the exact (prefix) search.
  bool _fuzzyFailed = false;
  static const _searchDebounceDelay = Duration(milliseconds: 250);
  List<PlaceModel> _places = [];
  List<CategoryModel> _categories = [];
  CategoryModel? _selectedCategory;
  String _currentUserEmail = "";
  // Live location shown on the map ("you are here"). Null until the recenter
  // button is pressed — we never poll GPS in the background just to draw a dot.
  LatLng? _myLocation;
  double? _myAccuracyM;
  bool _locating = false;
  String _profileImageUrl = '';
  /// A mirror of [SavedSpotsStore.ids], re-synced on every notify. Mutable
  /// on purpose: the card's bookmark and the place sheet (handed this set by
  /// reference) fill or empty it at the tap, before the store has answered.
  /// A refusal rolls the store back and its notify rolls this back with it.
  /// This page's setState redraws the cards; an open place sheet is a modal
  /// route it does not rebuild, and redraws from its own store listener.
  final Set<int> _savedPlaceIds = {};
  // This user's own submitted ratings (place_id -> stars).
  final Map<int, double> _userRatings = {};
  // Places this user has completed (visited in real life).
  final Set<int> _completedPlaceIds = {};
  int _userLevel = 0;
  /// Places change when an admin approves one, which is not a thing that
  /// happens twice a minute.
  ///
  /// This was every 30 seconds, and _applyPlaces replaces the whole list --
  /// so every marker was rebuilt and every pin image re-resolved, forever,
  /// while Explore was open. Those pin bitmaps share `PaintingBinding`'s
  /// ImageCache with the map tiles, so the churn evicted tiles as fast as they
  /// arrived. Five minutes, plus the refresh on resume, keeps the map current
  /// without competing with it.
  ///
  /// And only while Explore is on screen and the app is in front: it lives in
  /// the tab stack and is never disposed, so the bare timer this replaced kept
  /// refreshing a page nobody was looking at, and re-resolving every pin image
  /// to do it, until the OS froze the process (QA A-09).
  late final ForegroundPoller _refresh;

  /// The Earth surface past the map's floor (widgets/globe_view.dart). Its
  /// tiles are loaded as the map nears the floor and freed once it is well
  /// above.
  final GlobeAssets _globeAssets = GlobeAssets();
  late final GlobeController _globe;
  final PinchPastFloor _pinch = PinchPastFloor();

  /// Which of the map's tiles have landed, so the surface leaves a hand-back
  /// only once the map under it shows the same picture.
  final MapTileWatch _mapTiles = MapTileWatch();

  /// This pinch on the map is driving the surface.
  bool _pinchDrives = false;

  /// This pinch went past the floor before the surface could draw it.
  bool _pinchLate = false;

  /// How far past the floor the fingers were when a late take-over came:
  /// the surface starts at the map's own picture and follows the fingers
  /// from there, rather than jump to catch up with them.
  double _pinchLag = 0;

  /// Explore is moving the map itself, under the surface: not code asking
  /// to go somewhere.
  bool _movingMapForGlobe = false;

  /// Where code wanted the map while the surface was up: the surface flies
  /// there and hands back, and the map goes on to this. [_flights] counts
  /// them, so a cluster tap can tell whether its fit moved anything.
  ({LatLng centre, double zoom})? _flightTarget;
  int _flights = 0;

  /// One number per hand-back, so the wait of one outlived by another stops;
  /// and where the map goes on to once the surface has gone.
  int _handBacks = 0;
  ({LatLng centre, double zoom})? _afterHandBack;

  /// The longest the surface waits over the map for the map's tiles (no
  /// signal, a slow network): then the map shows as it is.
  static const _handBackTimeout = Duration(milliseconds: 800);

  /// The map's last stretch after a flight, from its floor to where code
  /// wanted it, and a cluster tap's flight in.
  late final AnimationController _mapTween;
  ({LatLng from, LatLng to, double z0, double z1})? _mapGoing;

  /// Mirrors of the globe's `covers` and `visible`, and whether it shows
  /// space behind the status bar, so this page rebuilds when they flip, not
  /// on every frame of a curl.
  bool _globeCovers = false;
  bool _globeVisible = false;
  bool _globeLightBar = false;

  /// The status bar's height, where the surface is looked at for space.
  double _statusBarHeight = 0;

  /// Light icons over space: the dark ones the map needs would vanish on it
  /// (recurring bug 3).
  static const _globeStatusBar = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
  );

  // "Near a location" search mode — results come pre-filtered (10-mile
  // radius) and pre-sorted (rating desc, distance tiebreak) from the server.
  bool _nearbyActive = false;
  bool _nearbyLoading = false;
  String _nearbyLabel = '';
  List<PlaceModel> _nearbyPlaces = [];
  Map<int, double> _nearbyDistancesMi = {};

  // Minimum-rating filter from the search bar (0 = any rating).
  double _minRating = 0;
  // Entry-cost filter from the search bar: 'any' | 'free' | 'paid'.
  String _costFilter = 'any';

  // Top-Places list pagination: build cards in pages of [_listPageSize]
  // instead of all at once — big lists stay smooth. Resets on any filter
  // change; "Show more" reveals the next page.
  //
  // These children are spread into a ListView(children:), which builds every
  // one immediately — and a card that is built starts fetching its photo, even
  // while it is still far below the fold. A page of 20 therefore meant 20
  // photos racing each other the moment Explore opened. Eight is about one
  // screenful, so the rest are fetched only once someone asks for them.
  static const int _listPageSize = 8;
  int _listVisible = 8;
  void _resetListWindow() => _listVisible = _listPageSize;

  bool _matchesFilters(PlaceModel place) {
    final isCategoryMatch = _selectedCategory == null ||
        (place.categories?.any((c) => c.id == _selectedCategory!.id) ?? false);
    final isRatingMatch = place.meetsMinRating(_minRating);
    final isCostMatch =
        _costFilter == 'any' || (_costFilter == 'paid') == place.isPaid;
    if (_nearbyActive) {
      // Radius filtering already happened server-side; the search text is
      // the location name, not a place-name filter.
      return _nearbyDistancesMi.containsKey(place.id) &&
          isCategoryMatch &&
          isRatingMatch &&
          isCostMatch;
    }
    final isSearchMatch = matchesSearch(place, _searchQuery, _searchRanks);
    return isSearchMatch && isCategoryMatch && isRatingMatch && isCostMatch;
  }

  /// Ask the server for typo-tolerant matches once typing pauses. The local
  /// prefix match has already updated the list for this keystroke, so the
  /// pause costs the traveller nothing.
  void _scheduleFuzzySearch(String value) {
    _searchDebounce?.cancel();
    final term = value.trim();
    if (term.isEmpty) return;
    _searchDebounce = Timer(_searchDebounceDelay, () => _fuzzySearch(term));
  }

  Future<void> _fuzzySearch(String term) async {
    try {
      final email = _currentUserEmail;
      final res = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/places/fuzzy')
              .replace(queryParameters: {
            'q': term,
            // The server's ceiling; its default (50) would cap the ranks.
            'limit': '200',
            if (email.isNotEmpty) 'email': email,
          }))
          .timeout(const Duration(seconds: 10));
      // A reply to text that is no longer in the field answers nobody.
      if (!mounted || isStaleAreaResponse(term, _searchController.text)) {
        return;
      }
      if (res.statusCode != 200) {
        setState(() => _fuzzyFailed = true); // the local match stands
        return;
      }
      final ranks = SearchRanks.fromJson(
          json.decode(res.body) as Map<String, dynamic>);
      setState(() {
        _searchRanks = SearchRanks(term, ranks.scores);
        _fuzzyFailed = false;
        _resetListWindow();
      });
    } catch (e) {
      debugPrint('Fuzzy search error: $e'); // the local match stands
      if (mounted && !isStaleAreaResponse(term, _searchController.text)) {
        setState(() => _fuzzyFailed = true);
      }
    }
  }

  Future<void> _searchNearby(String query) async {
    // Enter searches an area; a spot search for the same text is moot.
    _searchDebounce?.cancel();
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    setState(() {
      _nearbyLoading = true;
      _searchFailed = false;
    });
    try {
      final response = await http.get(Uri.parse(
        '${ApiConfig.baseUrl}/api/app/places/search'
        '?location=${Uri.encodeQueryComponent(trimmed)}',
      ));
      if (!mounted) return;
      if (response.statusCode == 200) {
        final parsed = NearbySearchResult.fromJson(
            json.decode(response.body) as Map<String, dynamic>, trimmed);
        setState(() {
          _nearbyActive = true;
          _resetListWindow();
          _nearbyLabel = parsed.label;
          _nearbyPlaces = parsed.places;
          _nearbyDistancesMi = parsed.distances;
        });
        if (parsed.bounds != null) {
          // Frame the whole searched area on the map. maxZoom caps the fit
          // for tiny areas so the zoom can never run away to infinity.
          _mapController.fitSafe(
            CameraFit.bounds(
              bounds: parsed.bounds!,
              padding: const EdgeInsets.fromLTRB(50, 160, 50, 320),
              maxZoom: 16,
            ),
            fallbackCenter: parsed.bounds!.center,
            fallbackZoom: 11,
            context: 'search-bounds',
          );
        } else if (parsed.centerLat != null &&
            parsed.centerLon != null &&
            parsed.centerLat!.isFinite &&
            parsed.centerLon!.isFinite) {
          // Point-like result (an address): centre on it instead of fitting.
          _mapController.moveSafe(
              LatLng(parsed.centerLat!, parsed.centerLon!), 13,
              context: 'search-center');
        }
        if (parsed.places.isEmpty) {
          _showSnack('No spots in ${parsed.label} yet.');
        }
      } else if (response.statusCode == 404) {
        _showSnack("Couldn't find \"$trimmed\" — try a city or address.");
      } else {
        if (mounted) setState(() => _searchFailed = true);
        _showSnack('Location search failed. Please try again.');
      }
    } catch (e) {
      debugPrint('Nearby search error: $e');
      if (mounted) setState(() => _searchFailed = true);
      _showSnack('Location search failed. Check your connection.');
    } finally {
      if (mounted) setState(() => _nearbyLoading = false);
    }
  }

  void _clearNearby() {
    setState(() {
      _searchFailed = false;
      _nearbyActive = false;
      _nearbyLabel = '';
      _nearbyPlaces = [];
      _nearbyDistancesMi = {};
      _resetListWindow();
    });
  }

  @override
  void initState() {
    super.initState();

    _slideController = AnimationController(
      vsync: this,
      duration: GoYoMotion.quick,
    );
    _slideAnimation = CurvedAnimation(
      parent: _slideController,
      curve: Easing.legacyDecelerate,
    );
    _slideController.forward();

    WidgetsBinding.instance.addObserver(this);
    // Saved spots: the store's notify is the live signal, from this page or
    // any other. Seeded from what it already holds, so a second open paints
    // its bookmarks at once: a load that answers the same IDs announces
    // nothing, and the mirror would stay empty until the next change.
    _savedPlaceIds.addAll(SavedSpotsStore.instance.ids);
    SavedSpotsStore.instance.addListener(_onSavedSpotsChanged);
    // Deep links from the home page (highlight/destination taps, chips).
    ExploreFocus.instance.addListener(_consumeExploreFocus);
    _fetchCategories();
    _fetchPlaces();
    _loadUserData();
    _refresh = ForegroundPoller(
      period: const Duration(minutes: 5),
      onTick: () {
        if (!mounted) return;
        _fetchPlaces();
      },
    )..active = widget.active;
    TabRefresh.request.addListener(_onTabRefresh);
    _globe = GlobeController(vsync: this, onFloor: _onGlobeFloor)
      ..addListener(_onGlobeChanged);
    _mapTween = AnimationController(vsync: this, duration: GoYoMotion.settle)
      ..addListener(_onMapTween);
    _reveal = AnimationController(vsync: this, duration: GoYoMotion.settle)
      ..addStatusListener(_onRevealStatus);
    _pinFade =
        CurvedAnimation(parent: _reveal, curve: const Interval(0, 0.6));
  }

  /// The list's pull-to-refresh, so a hold on the tab can show the same
  /// spinner.
  final _pullKey = GlobalKey<RefreshIndicatorState>();

  /// The places list's scroll position, handed over by the sheet's builder.
  ScrollController? _listScroll;

  /// A hold on Explore's nav-bar tab (TabRefresh): back to the start, then
  /// what pulling the list down does, spinner and all. A list scrolled far
  /// down goes back to its first place, and a sheet pulled up over the map
  /// comes down to where Explore opens, so the map shows again. Both move
  /// first, so the spinner lands at the top of the settled list.
  Future<void> _onTabRefresh() async {
    if (!mounted || !TabRefresh.isFor(TabRefresh.explore)) return;
    final still = MediaQuery.of(context).disableAnimations;
    // One after the other: the sheet's scroll position is shared with its
    // size, and moving both at once left the list where it was.
    try {
      final list = _listScroll;
      if (list != null && list.hasClients && list.offset > 0) {
        if (still) {
          list.jumpTo(0);
        } else {
          await list.animateTo(0,
              duration: GoYoMotion.settle, curve: Curves.easeOut);
        }
      }
      if (!mounted) return;
      if (_sheetController.isAttached) {
        final target =
            exploreSheetTargetAfterHold(_sheetController.size, _sheetRestSize);
        if (target != null) {
          if (still) {
            _sheetController.jumpTo(target);
          } else {
            await _sheetController.animateTo(target,
                duration: GoYoMotion.settle, curve: Curves.easeOut);
          }
        }
      }
    } catch (_) {
      // A move cut short by a finger still ends here; the refresh goes ahead.
    }
    if (!mounted) return;
    final pull = _pullKey.currentState;
    if (pull != null) {
      pull.show();
    } else {
      unawaited(_fetchPlaces(force: true));
    }
  }

  @override
  void didUpdateWidget(ExplorePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _refresh.active = widget.active;
    _globe.active = widget.active;
    // Off screen mid hand-back: nobody is waiting to see the map's tiles.
    if (!widget.active && _globe.phase == GlobePhase.leaving) {
      _finishHandBack();
    }
    // Off screen with the globe away: its pictures are memory nobody sees.
    if (!widget.active && !_globe.visible) _releaseGlobeAssets();
  }

  /// Re-syncs the mirror from the store and redraws the pins and cards. This
  /// used to refetch the whole list on every bookmark anywhere, Explore's own
  /// taps included.
  void _onSavedSpotsChanged() {
    if (!mounted) return;
    setState(() {
      _savedPlaceIds
        ..clear()
        ..addAll(SavedSpotsStore.instance.ids);
    });
  }

  /// Fulfil a pending home-page request: jump to a spot (map + sheet) or
  /// pre-select a category. Requests stay pending until the data needed to
  /// honour them (places/categories) has loaded.
  void _consumeExploreFocus() {
    if (!mounted) return;
    final focus = ExploreFocus.instance;

    if (focus.takeLocate()) {
      // After this frame, so the map is laid out before the camera moves.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _goToMyLocation();
      });
    }

    if (focus.pendingPlaceId != null && _places.isNotEmpty) {
      final id = focus.pendingPlaceId!;
      final match = _places.where((p) => p.id == id).toList();
      if (match.isNotEmpty) {
        focus.takePlace();
        _focusRefetched = false;
        final place = match.first;
        setState(() {
          // Clear filters that could hide the spot.
          _searchQuery = '';
          _searchRanks = null;
          _searchDebounce?.cancel();
          _searchController.clear();
          _selectedCategory = null;
          _clearNearby();
        });
        // A deep link to a spot with an unreadable coordinate would fly the
        // camera to Null Island; show the sheet without moving instead.
        if (place.hasValidLocation) {
          _mapController.moveSafe(LatLng(place.latitude, place.longitude), 15,
              context: 'place-focus');
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showPlaceSheet(place);
        });
      } else if (!_focusRefetched) {
        // Not in this copy of the list, which may be a cached one from before
        // the spot was approved (a share link to a new spot). Ask the server
        // once; _fetchPlaces comes back here when it has answered.
        _focusRefetched = true;
        unawaited(_fetchPlaces(force: true));
      } else {
        // Still unknown after a fresh list (deleted/rejected spot) — drop it.
        _focusRefetched = false;
        focus.takePlace();
      }
    }

    if (focus.pendingCategory != null && _categories.isNotEmpty) {
      // Plural-insensitive: the home chips are free text ("Mountains"),
      // the map categories come from the DB ("Mountain").
      String norm(String s) {
        var v = s.toLowerCase().trim();
        if (v.endsWith('s')) v = v.substring(0, v.length - 1);
        return v;
      }

      final name = norm(focus.takeCategory()!);
      final match = _categories.where((c) => norm(c.name) == name).toList();
      setState(() {
        _selectedCategory = match.isNotEmpty ? match.first : null;
      });
    }
  }

  @override
  void dispose() {
    TabRefresh.request.removeListener(_onTabRefresh);
    _globe.removeListener(_onGlobeChanged);
    _globe.dispose();
    _mapTween.dispose();
    _pinFade.dispose();
    _reveal.dispose();
    _pinFrames.dispose();
    _globeAssets.dispose();
    _refresh.dispose();
    ExploreFocus.instance.removeListener(_consumeExploreFocus);
    SavedSpotsStore.instance.removeListener(_onSavedSpotsChanged);
    WidgetsBinding.instance.removeObserver(this);
    _slideController.dispose();
    _pinView.dispose();
    // Before its notifier: a build still running elsewhere then lands
    // nowhere rather than on a disposed one.
    _clusters.dispose();
    _clustersReady.dispose();
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadUserData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email') ?? '';
      // Avatar for the "you are here" puck. This used to prefix the API host
      // and hand that straight to Image.network, which the API 302'd to the
      // full original for a 40 px puck. The thumb is the right size, and it
      // is the very key AvatarCache warmed, so it paints from disk.
      final avatar = ApiConfig.mediaUrl(
              ApiConfig.mediaPath(prefs.getString('profile_image_url')),
              variant: ImageVariant.thumb) ??
          '';
      if (!mounted) return;
      setState(() {
        _currentUserEmail = email;
        _profileImageUrl = avatar;
      });
      // Shared with Saved, Profile and the route map, and deduped: one
      // request however many of them open together. A guest's IDs come
      // from the device list, inside the store.
      SavedSpotsStore.instance.load(maxAge: SavedSpotsStore.fresh);
      _fetchUserRatings();
      _fetchProgress();
    } catch (e) {
      debugPrint("Error loading user data: $e");
    }
  }

  Future<void> _fetchCategories() async {
    try {
      // Categories barely change — a long persisted cache makes the filter
      // chips appear instantly on every launch.
      final body = await ApiCache.instance.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/categories'),
        ttl: const Duration(hours: 6),
        persist: true,
      );
      if (body != null && mounted) {
        final List<dynamic> data = json.decode(body);
        setState(() {
          _categories =
              data.map((json) => CategoryModel.fromJson(json)).toList();
        });
      }
    } catch (e) {
      debugPrint("Error fetching categories: $e");
    }
  }

  void _applyPlaces(String body) {
    if (!mounted) return;
    final List<dynamic> data = json.decode(body);
    setState(() {
      _places = data.map((json) => PlaceModel.fromJson(json)).toList();
    });
  }

  void _showExpiredPlaces(String body) {
    _applyPlaces(body);
    // Open a spot Home asked for only if this copy has it: one it lacks waits
    // for the new list rather than being looked for twice.
    final id = ExploreFocus.instance.pendingPlaceId;
    if (_places.any((p) => p.id == id)) _consumeExploreFocus();
  }

  Future<void> _fetchPlaces({bool force = false}) async {
    try {
      // Sending the email brings back the user's own pending submissions,
      // which show on their map (amber pins) while awaiting review. The
      // first fetch runs before _loadUserData has set the email, so it is
      // read here: it went out without one, painting the guest copy (no
      // pending pins) from a second cache entry of the same list.
      final email = _currentUserEmail.isNotEmpty
          ? _currentUserEmail
          : (await SharedPreferences.getInstance()).getString('user_email');
      // Stale-while-revalidate: the map paints from cache immediately;
      // a background refresh (past half-TTL) updates the pins in place.
      final body = await ApiCache.instance.get(
        ApiConfig.placesUri(email),
        ttl: const Duration(minutes: 2),
        persist: true,
        force: force,
        onRefresh: _applyPlaces,
        // An expired list still shows while a new one is fetched; before, the
        // map waited for the server with a list already on the phone.
        onExpired: _places.isEmpty ? _showExpiredPlaces : null,
      );
      if (body != null && mounted) {
        _applyPlaces(body);
        _placesLoadFailed = false;
        // A home-page deep link may have arrived before places loaded.
        _consumeExploreFocus();
      } else if (mounted) {
        // Null means the fetch failed AND there was nothing cached; the cache
        // knows which kind of failure it was.
        setState(() => _placesLoadFailed = true);
      }
    } catch (e) {
      debugPrint("Error fetching places: $e");
      if (mounted) setState(() => _placesLoadFailed = true);
    }
    // No second offline fallback is needed here: ApiCache.get already returns
    // its persisted copy when the network fails (`fresh ?? entry?.body`), so
    // the last good place list paints with no signal. The downloaded-area
    // store this used to read only ever helped a cold install that was also
    // offline, and it is gone with the area downloader.
  }

  /// Where the camera is, so the marker layer can draw only what is on
  /// screen. Updated from onPositionChanged, and only when it has moved enough
  /// to change what is visible -- that callback fires per frame during a drag.
  /// Set when the last area search could not be completed at all.
  ///
  /// Without it the panel fell back to filtering the cached list and
  /// reported "No places match your search" -- true of the local list,
  /// and a flat contradiction of the snack that had just said the search
  /// failed. Offline, searching Paris said GoYo had nothing there.
  bool _searchFailed = false;

  /// Set when the place list could not be loaded and nothing was cached,
  /// so the panel says that instead of "No places on the map yet".
  bool _placesLoadFailed = false;

  /// A requested spot was missing from the list and a fresh one was asked
  /// for; a second miss then drops the request (_consumeExploreFocus).
  bool _focusRefetched = false;

  /// The view, and the cluster level, the markers on the map were last
  /// chosen for.
  ///
  /// Only the markers listen: this was page state, so every frame of a pan
  /// rebuilt the search bar, the chips and the whole list as well.
  final ValueNotifier<({LatLngBounds? bounds, int level})> _pinView =
      ValueNotifier((bounds: null, level: 6));

  /// Every place, gathered per zoom level (services/place_clusters.dart).
  /// 1,000+ UK places were one Marker each, culled to the screen and thinned
  /// by `topmostPins`, and zoomed out they piled up. Now each level draws
  /// the nodes of one precomputed level: numbered bubbles that never
  /// overlap, and single pins; from zoom 11 in, every place is its own pin.
  ///
  /// `build()` hands it the lists' key each time, which costs one `==` when
  /// nothing changed. A big list builds on another isolate, and
  /// [_clustersReady] says when it lands. It and [_pinView] are all the
  /// marker layer listens to, so a pan rebuilds the markers, never the page.
  /// The globe's pins are read in the page's build, so while it is up a
  /// landing builds the page too, or the globe would keep the old filters.
  late final ClusterBuilder _clusters = ClusterBuilder(onReady: () {
    _clustersReady.value++;
    if (_globeVisible && mounted) setState(() {});
  });

  /// The pair the map draws, so a test can see that no index was built
  /// again.
  @visibleForTesting
  ClusterPair? get clustersForTest => _clusters.current;
  final ValueNotifier<int> _clustersReady = ValueNotifier(0);

  /// [_places] by id, for the index's ids. Built again only when the list
  /// itself is replaced.
  Map<int, PlaceModel> get _placesById {
    if (!identical(_placesByIdOf, _places)) {
      _placesByIdOf = _places;
      final byId = <int, PlaceModel>{};
      // The first mappable row of an id, as [_splitForClusters] keeps it.
      for (final p in _places) {
        if (p.hasValidLocation) byId.putIfAbsent(p.id, () => p);
      }
      _placesByIdCache = byId;
    }
    return _placesByIdCache;
  }

  List<PlaceModel>? _placesByIdOf;
  Map<int, PlaceModel> _placesByIdCache = const {};

  /// Below this, pins are drawn as plain markers with no photograph.
  ///
  /// Each photo pin decodes a ~320 px bitmap into PaintingBinding's ImageCache
  /// -- the same cache the map tiles use. Zoomed out to a whole country every
  /// pin decoded at once and evicted tiles as fast as they arrived, which is
  /// most of why the map looked broken at low zoom. At this distance a 38 px
  /// photograph is unreadable anyway.
  static const double _photoPinMinZoom = 9.0;

  void _onCameraChanged(MapCamera camera) {
    final bounds = camera.visibleBounds;
    final drawn = _pinView.value;
    // Markers change only at a whole level: within one, the same nodes just
    // move with the map. At the floor the level is the index's lowest, 4,
    // and the Earth surface draws that same level of the one index, so the
    // two show the same markers when it takes over from the map. From
    // [kClusterReveal] in it is one level, so the pins and their decoded
    // photos stay for as long as the view is inside what they were chosen
    // for.
    final level = PlaceClusterIndex.levelFor(camera.zoom,
        revealed: drawn.level >= kClusterReveal);
    if (level == drawn.level && !pinsNeedRefresh(drawn.bounds, bounds)) {
      return;
    }
    _pinView.value = (bounds: bounds, level: level);
    _setRevealed(level >= kClusterReveal);
  }

  /// Whether every place stands as its own pin: the view is at
  /// [kClusterReveal] or closer.
  bool _revealed = false;

  /// How far the pins have come out of their bubbles: 0 gathered, 1 each at
  /// its own point. Turned round mid-way it goes back from where it is, so a
  /// pinch that changes its mind never makes a pin jump.
  late final AnimationController _reveal;

  /// The pins are there before they have reached their points.
  late final CurvedAnimation _pinFade;
  late final Animation<double> _pinLeave = ReverseAnimation(_pinFade);

  /// The map's own pin, drawn once into the pictures every spot's is made of.
  final PinFrames _pinFrames = PinFrames((look) =>
      _MapPin(saved: look.saved, pending: look.pending, dimmed: false));

  /// What the map has finished leaving is not kept.
  void _onRevealStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _groupMarkers = const [];
    } else if (status == AnimationStatus.dismissed) {
      _brightPins = _fadedPins = _noPins;
    }
  }

  void _setRevealed(bool revealed) {
    if (revealed == _revealed) return;
    _revealed = revealed;
    if (!widget.active) {
      // Nobody is watching, as with the map's own eased moves.
      _reveal.value = revealed ? 1 : 0;
      return;
    }
    // Asked for less motion, the pins only fade (see [_spotLayers]).
    _reveal.duration = _globe.calm ? GoYoMotion.quick : GoYoMotion.settle;
    revealed ? _reveal.forward() : _reveal.reverse();
  }

  /// Every camera change the map makes, by gesture or by code. Three jobs
  /// for the Earth surface: load its tiles as the map nears its floor and
  /// free them well above; fly it to wherever code moves the map while it is
  /// up; and end a hand-back the moment the map moves. Search, area search, a
  /// Home deep link, Share Place, my location, fit-all and a cluster tap all
  /// move the map by code, so this one seam covers them without touching any
  /// of them.
  void _onMapEvent(MapEvent e) {
    if (!GlobeConfig.enabled) return;
    final zoom = e.camera.zoom;
    if (zoom <= GlobeConfig.warmBelowZoom) {
      // Asked again as the map moves, so the floor's own tiles are the ones
      // waiting when the pinch gets there. Not while the globe is up: it
      // asks for the tiles under it itself.
      if (!_globe.visible) unawaited(_globeAssets.warm(_floorCamera()));
    } else if (zoom > GlobeConfig.releaseAboveZoom && !_globe.visible) {
      _releaseGlobeAssets();
    }
    // flutter_map 8 reports fitCamera as a mapController move too.
    if (e is! MapEventWithMove || _movingMapForGlobe) return;
    if (_globe.phase == GlobePhase.leaving) {
      // The map is moving (a finger, or code): it is the map's turn now,
      // rather than a still surface over a map that moves.
      _dropHandBack();
    } else if (_globe.phase == GlobePhase.shown &&
        e.source == MapEventSource.mapController) {
      _flyGlobeTo(e.camera.center, e.camera.zoom);
    }
  }

  /// The map's view at its floor: the picture the Earth surface starts from.
  EarthCamera _floorCamera() {
    final c = _mapController.camera;
    return EarthCamera(
      lat: c.center.latitude,
      lon: c.center.longitude,
      zoom: GlobeConfig.floorZoom,
      bearing: c.rotation,
      size: c.nonRotatedSize,
    );
  }

  void _releaseGlobeAssets() {
    final state = _globeAssets.state;
    if (state == GlobeAssetState.ready || state == GlobeAssetState.loading) {
      _globeAssets.release();
    }
  }

  void _onGlobeChanged() {
    if (!mounted) return;
    final covers = _globe.covers, visible = _globe.visible;
    // Light icons only where the surface shows space behind the status bar:
    // over its land and sea the map's dark ones read, as over the map.
    final camera = _globe.camera;
    final light = visible &&
        _globe.alpha >= 0.5 &&
        camera != null &&
        showsSpaceAlong(camera, _statusBarHeight / 2);
    if (covers == _globeCovers &&
        visible == _globeVisible &&
        light == _globeLightBar) {
      return;
    }
    // Never mid-build: wait for the frame to finish, then look again.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _onGlobeChanged());
      return;
    }
    final gone = _globeVisible && !visible;
    setState(() {
      _globeCovers = covers;
      _globeVisible = visible;
      _globeLightBar = light;
    });
    if (!gone) return;
    _mapTiles.stop();
    // Gone in mid flight (its tiles failed): the map goes where code wanted
    // it, as it would have without the surface.
    final pending = _flightTarget;
    _flightTarget = null;
    if (pending != null) {
      _mapController.moveSafe(pending.centre, pending.zoom,
          context: 'globe-gone');
    }
    // Back on a map far below the floor (a search, a deep link) or off
    // screen: the tiles go now rather than at the next map move.
    if (!widget.active ||
        _mapController.camera.zoom > GlobeConfig.releaseAboveZoom) {
      _releaseGlobeAssets();
    }
  }

  void _onMapPointerDown(PointerDownEvent e) {
    _pinch.down(e.pointer, e.localPosition);
    // A finger on the map takes it from the last stretch of a flight.
    _stopMapGoOn();
  }

  /// A pinch that carries on closing once the map is at its floor: the Earth
  /// surface takes over from the map's own picture and curls under the
  /// fingers by the map's own law, and opening back past the floor is the
  /// map's own pinch again (services/globe_handover.dart).
  void _onMapPointerMove(PointerMoveEvent e) {
    if (!GlobeConfig.enabled) return;
    final camera = _mapController.camera;
    _pinch.move(e.pointer, e.localPosition,
        atFloor: camera.zoom <= GlobeConfig.floorZoom + 0.01,
        time: e.timeStamp);
    final fingers = _pinch.zoom, focal = _pinch.focal;
    if (fingers == null || focal == null) return;
    // The surface went from under the pinch (its tiles failed, a hand-back
    // by +): the map is the pinch's again, where it is.
    if (_pinchDrives && _globe.phase != GlobePhase.shown) _pinchDrives = false;
    if (!_pinchDrives) {
      // Not this pinch's to drive (the surface's own gesture, a settle), or
      // the fingers are on the map's side of the floor.
      if (_globe.phase == GlobePhase.shown ||
          fingers - _pinchLag >= GlobeConfig.floorZoom) {
        return;
      }
      if (!_globeAssets.readyFor(_floorCamera())) {
        // Normally drawn long ago, as the map passed zoom 5 on its way
        // down. If not, the map stays at its floor, as before the globe,
        // until the surface can draw exactly its picture.
        _pinchLate = true;
        unawaited(_globeAssets.warm(_floorCamera()));
        return;
      }
      if (_pinchLate) {
        _pinchLate = false;
        _pinchLag = fingers - GlobeConfig.floorZoom;
      }
      _globe.takeOver(
        lat: camera.center.latitude,
        lon: camera.center.longitude,
        bearing: camera.rotation,
      );
      if (_globe.phase != GlobePhase.shown) return;
      _pinchDrives = true;
    }
    final zoom = fingers - _pinchLag;
    if (zoom > GlobeConfig.floorZoom) {
      // Opened back past the floor: the map's own pinch from here on, from
      // the surface's picture.
      _pinchDrives = false;
      _globe.pinchTo(GlobeConfig.floorZoom, focal);
      final at = _globe.camera;
      if (at != null) _onGlobeFloor(at, flight: false);
      return;
    }
    _globe.pinchTo(zoom, focal);
  }

  void _onMapPointerUp(PointerUpEvent e) => _endPinch(_pinch.up(e.pointer));

  void _onMapPointerCancel(PointerCancelEvent e) =>
      _endPinch(_pinch.cancel(e.pointer));

  /// The pinch lifted. If it was driving the surface, the surface settles
  /// the way the fingers were going (decision 4): on to the whole Earth, or
  /// back to the map. One the system took away goes back to the map, since
  /// nobody chose to leave it.
  void _endPinch(PinchEnd end) {
    // A third finger lifting is not the pinch ending.
    if (_pinch.focal != null) return;
    final drove = _pinchDrives;
    _pinchDrives = false;
    _pinchLate = false;
    _pinchLag = 0;
    if (!drove || _globe.phase != GlobePhase.shown) return;
    _globe.settle(zoomVelocity: end.cancelled ? 1 : end.zoomVelocity);
  }

  /// The − button at the map's floor: the whole Earth in one press
  /// (decision 3), from the map's own picture once the surface can draw it.
  /// Nothing happens if it can't, as before the globe existed.
  Future<void> _enterGlobeByButton() async {
    if (!await _globeAssets.readyToDraw(_floorCamera()) ||
        !mounted ||
        _globe.phase == GlobePhase.shown) {
      return;
    }
    final camera = _mapController.camera;
    // Moved while it waited (a pan, a search): not the picture drawn for.
    if (camera.zoom > GlobeConfig.floorZoom + 0.01 ||
        !_globeAssets.readyFor(_floorCamera())) {
      return;
    }
    _globe.enterAnimated(
      lat: camera.center.latitude,
      lon: camera.center.longitude,
      bearing: camera.rotation,
    );
  }

  /// Explore moves the map itself, under the surface: never taken in
  /// [_onMapEvent] for code asking to go somewhere.
  void _moveMapForGlobe(LatLng centre, double zoom, double rotation) {
    if (!zoom.isFinite || !rotation.isFinite) return;
    _movingMapForGlobe = true;
    try {
      _mapController.moveAndRotate(centre, zoom, rotation);
    } finally {
      _movingMapForGlobe = false;
    }
  }

  /// The surface came up to the map's floor (a pinch opened past it, a
  /// release or + that settled there, the end of a flight): the map is put
  /// exactly where the surface is, turned as it is, and handed back to. The
  /// surface stays over it, untouchable, until the map's tiles there have
  /// landed and faded in, so the hand-back is one picture throughout.
  void _onGlobeFloor(EarthCamera camera, {required bool flight}) {
    if (!mounted) return;
    _afterHandBack = flight ? _flightTarget : null;
    _flightTarget = null;
    _mapTiles.start();
    _moveMapForGlobe(LatLng(camera.lat, camera.lon), GlobeConfig.floorZoom,
        camera.bearing);
    _globe.handBack();
    final handBack = ++_handBacks;
    Duration? began;
    void check(Duration now) {
      if (!mounted || handBack != _handBacks) return;
      // Taken back by a pinch or −: this hand-back is over.
      if (_globe.phase == GlobePhase.shown) return;
      began ??= now;
      final waiting = _globe.phase == GlobePhase.leaving &&
          !_mapTiles.readyFor(_mapController.camera) &&
          now - began! < _handBackTimeout;
      if (!waiting) {
        _finishHandBack();
        return;
      }
      SchedulerBinding.instance.addPostFrameCallback(check);
      SchedulerBinding.instance.scheduleFrame();
    }

    SchedulerBinding.instance.addPostFrameCallback(check);
    SchedulerBinding.instance.scheduleFrame();
  }

  /// The map under the surface shows the same picture (or the wait is over,
  /// or Explore left the screen): the surface goes, and after a flight the
  /// map goes on to where code wanted it.
  void _finishHandBack() {
    _handBacks++;
    _mapTiles.stop();
    final then = _afterHandBack;
    _afterHandBack = null;
    _globe.hide();
    if (then != null) _mapGoOn(then);
  }

  /// The map moved mid hand-back (a finger, a button, code): the surface
  /// goes at once, and nothing goes on after it.
  void _dropHandBack() {
    _handBacks++;
    _afterHandBack = null;
    _mapTiles.stop();
    _globe.hide();
  }

  /// Code wants the map somewhere while the surface is up (search, a link,
  /// a cluster): the surface turns the short way round and climbs to the
  /// floor there, and the map goes on to [zoom] once it has taken over.
  void _flyGlobeTo(LatLng centre, double zoom) {
    final flight = ++_flights;
    _flightTarget = (centre: centre, zoom: zoom);
    // Once the code that moved the map is done with the camera it asked
    // for: under the surface the map then waits at the floor of where it is
    // going, so its tiles there load during the flight.
    scheduleMicrotask(() {
      if (!mounted || flight != _flights || _globe.phase != GlobePhase.shown) {
        return;
      }
      _moveMapForGlobe(
          centre, GlobeConfig.floorZoom, _mapController.camera.rotation);
      _globe.flyTo(lat: centre.latitude, lon: centre.longitude);
    });
  }

  /// After a flight: the map from its floor on to where code wanted it, in
  /// one short move, so the curl and this read as one. A tap on a bubble or a
  /// pile of pins flies in with the same move, from wherever the map is.
  void _mapGoOn(({LatLng centre, double zoom}) to) {
    final from = _mapController.camera;
    _stopMapGoOn();
    if (_globe.calm || !widget.active) {
      _mapController.moveSafe(to.centre, to.zoom, context: 'globe-flight');
      return;
    }
    _mapGoing = (from: from.center, to: to.centre, z0: from.zoom, z1: to.zoom);
    _mapTween.forward(from: 0);
  }

  void _onMapTween() {
    final g = _mapGoing;
    if (g == null) return;
    final t = Curves.easeInOut.transform(_mapTween.value);
    // The short way round, across the antimeridian if that is shorter.
    var dLon = (g.to.longitude - g.from.longitude) % 360;
    if (dLon > 180) dLon -= 360;
    var lon = g.from.longitude + dLon * t;
    if (lon > 180) lon -= 360;
    if (lon < -180) lon += 360;
    _mapController.moveSafe(
      LatLng(g.from.latitude + (g.to.latitude - g.from.latitude) * t, lon),
      g.z0 + (g.z1 - g.z0) * t,
      context: 'globe-flight',
    );
  }

  void _stopMapGoOn() {
    _mapGoing = null;
    if (_mapTween.isAnimating) _mapTween.stop();
  }

  /// A cluster on the globe: fly in until its spots stand apart, framed as
  /// fit-all frames them. The fit is a code move, so the surface flies there.
  void _flyToCluster(List<int> ids) {
    final wanted = ids.toSet();
    final targets = _places
        .where((p) => wanted.contains(p.id) && p.hasValidLocation)
        .toList();
    if (targets.isEmpty) return;
    final flights = _flights;
    _fitPlaces(targets);
    // A fit that lands exactly where the map already was moves nothing and
    // says nothing: fly to where the map is.
    if (_flights == flights && _globe.phase == GlobePhase.shown) {
      final c = _mapController.camera;
      _flyGlobeTo(c.center, c.zoom);
    }
  }

  /// The spots for the globe: the map's own markers at the floor, where the
  /// two swap, in the map's order (faded under bright). A spot is its pin,
  /// a group the map's bubble, both at the node's point, so the swap never
  /// shows. Nothing until the first index is built, as on the map.
  List<EarthPin> _globePins() {
    final pair = _clusters.current;
    if (pair == null) return const [];
    final byId = _placesById;
    final pins = <EarthPin>[];
    void add(PlaceClusterIndex? index, {required bool dimmed}) {
      if (index == null) return;
      for (final node in index.nodesAt(kClusterFloor)) {
        if (node.isSingle) {
          final place = byId[node.key];
          if (place == null) continue;
          pins.add(EarthPin(
            id: place.id,
            lat: node.lat,
            lon: node.lon,
            saved: _savedPlaceIds.contains(place.id),
            pending: place.isPending,
            dimmed: dimmed,
          ));
        } else {
          // Both indexes number their groups from -1, so this id may repeat:
          // the globe answers a bubble's tap with its members, never its id.
          pins.add(EarthPin(
            id: node.key,
            lat: node.lat,
            lon: node.lon,
            saved: node.ids.any(_savedPlaceIds.contains),
            dimmed: dimmed,
            count: node.count,
            members: node.ids,
          ));
        }
      }
    }

    add(pair.rest, dimmed: true);
    add(pair.match, dimmed: false);
    return pins;
  }

  /// The places the map can draw, as the cluster index takes them: those
  /// that pass the filters, and those a filter hides, which are drawn faded
  /// underneath. One walk of the list. A repeated id keeps its first
  /// row, as [_placesById] does, so a doubled row can't put one spot in both
  /// indexes.
  (List<ClusterPoint>, List<ClusterPoint>) _splitForClusters() {
    final match = <ClusterPoint>[], rest = <ClusterPoint>[];
    final seen = <int>{};
    for (final p in _places) {
      if (!p.hasValidLocation || !seen.add(p.id)) continue;
      (_matchesFilters(p) ? match : rest)
          .add(ClusterPoint(p.id, p.latitude, p.longitude));
    }
    return (match, rest);
  }

  /// The markers the map shows, chosen by [_chooseMarkers]: the bubbles and
  /// lone pins of a level that gathers, or every place's pin from
  /// [kClusterReveal] in. Both are held only while one turns into the other.
  List<Marker> _groupMarkers = const [];

  _PinLayer _brightPins = _noPins, _fadedPins = _noPins;
  static const _PinLayer _noPins = (markers: [], nodes: [], index: null);

  /// What they were chosen from.
  ClusterPair? _markersPair;
  List<PlaceModel>? _markersPlaces;
  ({LatLngBounds? bounds, int level})? _markersView;
  (int, int, bool, bool)? _markersLook;

  /// Chooses the markers for [_pinView]: the nodes of its level inside the
  /// view and a quarter screen past it, or the whole level before the map
  /// has said where it is.
  ///
  /// The lists stay the same until the clusters, the view, the place list
  /// or a marker's look changes, so flutter_map only moves the markers it
  /// has, and a kept marker keeps its element and its decoded photo. A new
  /// place list chooses again even before its clusters land, so no pin
  /// keeps a place the list has replaced. The look is the saved set, which
  /// changes in place, the theme, which the pins and bubbles read as they
  /// build, and how a bubble leaves.
  void _chooseMarkers() {
    final pair = _clusters.current;
    final view = _pinView.value;
    final look = (
      Object.hashAllUnordered(_savedPlaceIds),
      _savedPlaceIds.length,
      GoYo.dark,
      _globe.calm,
    );
    if (identical(pair, _markersPair) &&
        identical(view, _markersView) &&
        identical(_places, _markersPlaces) &&
        look == _markersLook) {
      return;
    }
    _markersPair = pair;
    _markersView = view;
    _markersPlaces = _places;
    _markersLook = look;
    if (pair == null) {
      _groupMarkers = const [];
      _brightPins = _fadedPins = _noPins;
    } else if (view.level >= kClusterReveal) {
      final rest = pair.rest;
      _brightPins = _pinsFor(pair.match, dimmed: false);
      _fadedPins = rest == null ? _noPins : _pinsFor(rest, dimmed: true);
    } else {
      _groupMarkers = _groupsFor(pair);
    }
  }

  /// [index]'s nodes for [_pinView].
  List<ClusterNode> _nodesInView(PlaceClusterIndex index) {
    final (:bounds, :level) = _pinView.value;
    if (bounds == null) return index.nodesAt(level);
    // A margin so a marker just off-screen is ready before it scrolls in.
    // And, where places are gathered, at least a node's reach: it is drawn
    // at its seed, and its spots lie within twice the radius of it at its
    // level (each level above adds half as much again), so a seed that far
    // past the edge can still hold a spot on screen. Worked out in degrees
    // of longitude; a pixel spans fewer of latitude, so it covers north and
    // south too.
    final reach = level >= kClusterReveal
        ? 0.0
        : 2 * kClusterRadius * 360 / (256 * (1 << level));
    final latPad = math.max((bounds.north - bounds.south) * 0.25, reach);
    final lonPad = math.max((bounds.east - bounds.west) * 0.25, reach);
    return index.query(
      level,
      south: bounds.south - latPad,
      west: bounds.west - lonPad,
      north: bounds.north + latPad,
      east: bounds.east + lonPad,
    );
  }

  /// A gathering level's markers: a bubble for a group, its pin for a spot
  /// that stands alone. Faded markers go first, so the ones that match are
  /// drawn over them.
  List<Marker> _groupsFor(ClusterPair pair) {
    final byId = _placesById;
    final photos = _pinView.value.level >= _photoPinMinZoom;
    final markers = <Marker>[];
    void add(PlaceClusterIndex index, {required bool dimmed}) {
      for (final node in _nodesInView(index)) {
        if (!node.isSingle) {
          markers.add(_bubbleMarker(node, dimmed: dimmed));
          continue;
        }
        // A spot the new list dropped, while its clusters still build
        // elsewhere: no pin, rather than one that opens a spot now gone.
        final place = byId[node.key];
        if (place == null) continue;
        // Under its own pin as the map opens: see [_spotLayers].
        markers.add(_pinMarker(place, node,
            dimmed: dimmed, photos: photos, fade: dimmed ? _pinLeave : null));
      }
    }

    final rest = pair.rest;
    if (rest != null) add(rest, dimmed: true);
    add(pair.match, dimmed: false);
    return markers;
  }

  /// A pin for every place [index] holds in the view, none left out for
  /// standing close to another. In the index's order, north to south, but
  /// the traveller's own spots awaiting review come over the rest, and saved
  /// ones over those, so neither is ever lost under a neighbour.
  _PinLayer _pinsFor(PlaceClusterIndex index, {required bool dimmed}) {
    final byId = _placesById;
    final markers = <Marker>[], nodes = <ClusterNode>[];
    final inView = _nodesInView(index);
    int rank(PlaceModel p) =>
        _savedPlaceIds.contains(p.id) ? 2 : (p.isPending ? 1 : 0);
    for (var over = 0; over <= 2; over++) {
      for (final node in inView) {
        final place = byId[node.key];
        if (place == null || rank(place) != over) continue;
        markers.add(_pinMarker(place, node,
            dimmed: dimmed, photos: true, fade: _pinFade));
        nodes.add(node);
      }
    }
    return (markers: markers, nodes: nodes, index: index);
  }

  /// The spot markers, and the change between bubbles and pins.
  ///
  /// As the map reveals its places each pin glides from its bubble's point
  /// to its own, fading in, while the bubble shrinks away; as it gathers them
  /// they go back the same way. It is the pins' map points that move, so a
  /// frame of it costs what a frame of a pan does: a fade over the whole
  /// layer had the phone draw the screen twice. A spot that stood alone
  /// already has nowhere to go: its two pins lie on each other, and the one
  /// underneath stays as it is, so it never blinks. One a filter hides is
  /// see-through, and two of those would show darker, so its lower pin fades.
  ///
  /// The pins are built a third at a time over the first frames, while they
  /// can hardly be seen: a city's worth at once held a frame. The bubbles are
  /// there only while they can be seen, and leave without being built again.
  Widget _spotLayers() {
    _chooseMarkers();
    final t = _reveal.value;
    // Asked for less motion, only the fade is left.
    final glide = _globe.calm ? 1.0 : GoYoMotion.settleCurve.transform(t);
    final share =
        _reveal.status == AnimationStatus.forward ? math.min(1.0, t / 0.15) : 1.0;
    // What is on its way out takes no taps.
    Widget pins(String key, _PinLayer layer) => IgnorePointer(
          key: ValueKey(key),
          ignoring: !_revealed,
          child: MarkerLayer(markers: _glided(layer, glide, share)),
        );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_pinFade.value < 1)
          IgnorePointer(
            key: const ValueKey('spot-groups'),
            ignoring: _revealed,
            child: MarkerLayer(markers: _groupMarkers),
          ),
        if (_revealed || t > 0) ...[
          if (_fadedPins.markers.isNotEmpty)
            pins('spot-pins-faded', _fadedPins),
          pins('spot-pins', _brightPins),
        ],
      ],
    );
  }

  /// [layer]'s pins on the way from their bubbles, at [t] 0, to their own
  /// points at 1, where the list is the very one the map had. Only the first
  /// [share] of them.
  static List<Marker> _glided(_PinLayer layer, double t, double share) {
    if (t >= 1 && share >= 1) return layer.markers;
    final count = (layer.nodes.length * share).ceil();
    return [
      for (final (i, node) in layer.nodes.take(count).indexed)
        if (layer.index?.groupOf(node.key) case final from?
            when !from.isSingle)
          _moved(
            layer.markers[i],
            LatLng(
              PlaceClusterIndex.latOf(from.y + (node.y - from.y) * t),
              from.lon + (node.lon - from.lon) * t,
            ),
          )
        else
          layer.markers[i],
    ];
  }

  static Marker _moved(Marker m, LatLng to) => Marker(
        key: m.key,
        point: to,
        width: m.width,
        height: m.height,
        alignment: m.alignment,
        child: m.child,
      );

  /// One place's pin. Keyed by the place, so within a layer it keeps its
  /// element, and its decoded photo, from one choice of markers to the next.
  Marker _pinMarker(PlaceModel place, ClusterNode node,
      {required bool dimmed, required bool photos, Animation<double>? fade}) {
    final isSaved = _savedPlaceIds.contains(place.id);
    return Marker(
      key: ValueKey(place.id),
      point: LatLng(node.lat, node.lon),
      width: kPinBox.width,
      height: kPinBox.height,
      alignment: Alignment.topCenter,
      child: GestureDetector(
        onTapUp: (d) => _onPinTap(place, node, d),
        onLongPress: () => _showPlaceSheet(place),
        child: PinPicture(
          frames: _pinFrames,
          look: (saved: isSaved, pending: place.isPending),
          // Saved, it shows the bookmark instead.
          photo: isSaved ? null : _pinPhoto(place, photos: photos),
          dimmed: dimmed,
          fade: fade,
        ),
      ),
    );
  }

  /// The photo a pin shows for [place], if any. Pass the stored path
  /// through untouched: the pin resolves it to the small variant itself.
  String? _pinPhoto(PlaceModel place, {required bool photos}) =>
      photos && place.imageUrl != null && place.imageUrl!.isNotEmpty
          ? place.imageUrl
          : null;

  /// A pin opens its spot. Where the finger is on more than one pin's head
  /// the map flies in instead, until they come apart (see
  /// [pileFlightTarget]). At the closest zoom there is no further in to go,
  /// so there the pin touched opens.
  ///
  /// Spots that match the filters are looked for first, and faded ones only
  /// where none is. A tap on the pin's tail means that pin alone, and so does
  /// a screen reader's, which comes from no pointer Flutter knows and is
  /// given the pin's middle.
  void _onPinTap(PlaceModel place, ClusterNode node, TapUpDetails tap) {
    final here = <ClusterNode>[];
    final at = tap.localPosition;
    final camera = _mapController.camera;
    if (_revealed &&
        // A flight to it can land a hair short.
        camera.zoom < kClusterTop - 0.01 &&
        tap.kind != PointerDeviceKind.unknown &&
        (at - kPinHead).distance <= kPinHeadRadius) {
      final px = 256 * math.pow(2.0, camera.zoom);
      for (final layer in [_brightPins, _fadedPins]) {
        for (final n in layer.nodes) {
          final head =
              kPinHead + Offset((n.x - node.x) * px, (n.y - node.y) * px);
          if ((at - head).distance <= kPinHeadRadius) here.add(n);
        }
        if (here.isNotEmpty) break;
      }
    }
    if (here.length < 2) {
      _showPlaceSheet(place);
    } else {
      _mapGoOn(pileFlightTarget(here, camera, _fitPadding));
    }
  }

  /// A group's numbered bubble, centred on its seed. The faded index numbers
  /// its groups from -1 as the bright one does, so a faded bubble's key is
  /// marked apart: two markers with one key in the layer would throw.
  Marker _bubbleMarker(ClusterNode node, {required bool dimmed}) => Marker(
        key: dimmed ? ValueKey(('faded', node.key)) : ValueKey(node.key),
        point: LatLng(node.lat, node.lon),
        width: kClusterMarkerBox,
        height: kClusterMarkerBox,
        alignment: Alignment.center,
        child: _leaving(ClusterBubble(
          count: node.count,
          saved: node.ids.any(_savedPlaceIds.contains),
          dimmed: dimmed,
          semanticLabel: '${node.count} spots, zoom in',
          onTap: (_) => _onClusterTap(node),
        )),
      );

  /// A bubble shrinks away as its pins come out of it, or only fades where
  /// less motion is asked for.
  Widget _leaving(Widget bubble) => _globe.calm
      ? FadeTransition(opacity: _pinLeave, child: bubble)
      : ScaleTransition(scale: _pinLeave, child: bubble);

  /// A bubble flies the map in until it comes apart (see
  /// [clusterFlightTarget]). A tap while the map is still flying just sets
  /// a new target: the finger has already stopped the move where it was.
  void _onClusterTap(ClusterNode node) {
    _mapGoOn(clusterFlightTarget(node, _mapController.camera, _fitPadding));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Places are the poller's: it refreshes on coming back to the front, so
      // fetching them here too would fetch them twice per resume. The saved
      // IDs skip a resume within half a minute of their last answer.
      SavedSpotsStore.instance.load(maxAge: SavedSpotsStore.fresh);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: GoYo.inverseSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(GoYoRadius.chip)),
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      ),
    );
  }

  /// Recenter button: take a fresh GPS fix, drop the "you are here" puck and
  /// fly the camera to it. The fix is only taken on demand — nothing tracks
  /// the user in the background.
  Future<void> _goToMyLocation() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      // Showing a pin is happy with an approximate fix, so requireFine is off.
      final result = await getLocation();
      if (!result.ok) {
        _showLocationDenial(result);
        return;
      }
      final pos = result.position!;
      if (!mounted) return;
      final here = LatLng(pos.latitude, pos.longitude);
      setState(() {
        _myLocation = here;
        _myAccuracyM = pos.accuracy;
      });
      _mapController.moveSafe(here, 16.0, context: 'my-location');
      // Panning to the user shouldn't leave the sheet covering them.
      if (_sheetController.isAttached && _sheetController.size > 0.22) {
        _sheetController.animateTo(0.2,
            duration: GoYoMotion.settle, curve: Curves.easeOut);
      }
    } catch (_) {
      _showSnack('Could not get a GPS fix — try again outdoors');
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  /// Say what is actually wrong, and open Settings when that is the only way
  /// out. A snack reading "Location permission is needed" in front of a
  /// permanently denied permission is a dead end: the prompt it implies will
  /// never appear again.
  void _showLocationDenial(LocationResult result) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(result.message),
      duration: const Duration(seconds: 5),
      action: result.needsSettings
          ? SnackBarAction(
              label: 'Settings',
              onPressed: () => Geolocator.openAppSettings(),
            )
          // Location Accuracy lives in the device's location settings, not
          // in GoYo's app settings.
          : result.opensLocationSettings
              ? SnackBarAction(
                  label: 'Settings',
                  onPressed: () => Geolocator.openLocationSettings(),
                )
              : null,
    ));
  }

  /// The old recenter behaviour — fit every matching spot in view. Still
  /// reachable by long-pressing the recenter button.
  void _fitAllSpots() {
    final matches = _places.where(_matchesFilters).toList();
    // Belt and braces alongside the model-level coercion: one non-finite
    // coordinate makes LatLngBounds.fromPoints wholly NaN, and the degenerate
    // check below cannot catch it because every comparison against NaN is
    // false. Drop such spots rather than let them decide the camera.
    final usable = (matches.isNotEmpty ? matches : _places)
        // hasValidLocation, not isFinite: 0.0 is finite, and it is a real
        // point in the Gulf of Guinea that one unreadable row used to drag
        // this whole box to.
        .where((p) => p.hasValidLocation)
        .toList();
    _fitPlaces(usable);
  }

  /// Room a fit leaves for what floats over the map: the search bar and its
  /// chips above, the places sheet below. Fit-all and a tap on a bubble or a
  /// pile of pins frame spots inside it.
  static const _fitPadding = EdgeInsets.fromLTRB(60, 160, 60, 320);

  /// Frames [targets] on the map: fit-all's framing, shared with a cluster
  /// tap on the globe so the two cannot drift apart.
  void _fitPlaces(List<PlaceModel> targets) {
    if (targets.isEmpty) {
      _mapController.move(const LatLng(54.5, -2.0), 6.0);
      return;
    }
    if (targets.length == 1) {
      _mapController.moveSafe(
          LatLng(targets.first.latitude, targets.first.longitude), 12.0,
          context: 'single-spot');
      return;
    }
    final bounds = LatLngBounds.fromPoints(
      targets.map((p) => LatLng(p.latitude, p.longitude)).toList(),
    );
    // Degenerate bounds (all spots at ~the same point) would blow the fit
    // up to an infinite zoom — centre on the point instead.
    if ((bounds.north - bounds.south).abs() < 1e-6 &&
        (bounds.east - bounds.west).abs() < 1e-6) {
      _mapController.moveSafe(bounds.center, 14.0, context: 'degenerate-bounds');
      return;
    }
    _mapController.fitSafe(
      CameraFit.bounds(
        bounds: bounds,
        padding: _fitPadding,
        maxZoom: 16,
      ),
      // If the fit maths comes out non-finite, centring on the same bounds is
      // still the right place to be — just without the framing.
      fallbackCenter: bounds.center,
      fallbackZoom: 11,
      context: 'fit-all-spots',
    );
  }

  void _zoom(double delta) {
    if (_globe.phase == GlobePhase.shown) {
      // The surface's own sizes; + up to the floor hands back to the map.
      _globe.zoomStep(delta > 0 ? 1 : -1);
      return;
    }
    // Mid hand-back the map is already where the surface was: the press is
    // the map's.
    if (_globe.phase == GlobePhase.leaving) _dropHandBack();
    _stopMapGoOn();
    final camera = _mapController.camera;
    if (GlobeConfig.enabled &&
        delta < 0 &&
        camera.zoom <= GlobeConfig.floorZoom + 0.01) {
      unawaited(_enterGlobeByButton());
      return;
    }
    _mapController.moveSafe(camera.center, camera.zoom + delta,
        context: 'zoom-button');
  }

  Future<void> _handleMapLongPress(
    TapPosition tapPosition,
    LatLng point,
  ) async {
    // Two fingers that close a little past the floor and hold still never
    // win the map's pinch, so its long press fires under the Earth surface:
    // not a press on anything the traveller can see.
    if (_pinch.engaged || _globe.phase != GlobePhase.hidden) return;
    _showSnack('Fetching location details…');

    String placeName = "Unknown Location";
    try {
      final url = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse?format=json&lat=${point.latitude}&lon=${point.longitude}&zoom=18&addressdetails=1',
      );
      final response = await http.get(
        url,
        headers: {'User-Agent': ApiConfig.userAgent},
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data['display_name'] != null) {
          placeName = data['display_name'].split(',').first;
        }
      }
    } catch (e) {
      // Nothing to tell the traveller: the dialog opens either way, with
      // "Unknown Location" they can edit. What mattered was the timeout above
      // -- without one this await never returned on a stalled connection, so
      // the "Fetching location details…" snack stayed up and the dialog never
      // opened at all.
      debugPrint("Reverse geocoding error: $e");
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();

    if (_currentUserEmail.isEmpty) {
      _showSnack('Sign in to add new places.');
      return;
    }

    final nameCtrl = TextEditingController(text: placeName);
    final latCtrl =
        TextEditingController(text: point.latitude.toStringAsFixed(7));
    final lonCtrl =
        TextEditingController(text: point.longitude.toStringAsFixed(7));
    final descCtrl = TextEditingController();
    int? categoryId;
    String? imageUrl;
    bool uploading = false;
    bool submitting = false;
    bool isPaid = false;
    bool is24Hours = false;
    String? openTime; // "HH:MM"
    String? closeTime; // "HH:MM"

    String fmtTime(TimeOfDay t) =>
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

    InputDecoration dec(String hint) => softInputDecoration(
          hint: hint,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        );

    Widget label(String text) => Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 6),
          child: Text(text,
              style: GoYoType.strongSmall),
        );

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Container(
          padding: EdgeInsets.fromLTRB(
              24, 14, 24, 20 + MediaQuery.of(ctx).viewInsets.bottom),
          decoration: BoxDecoration(
            color: GoYo.floatSurface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(GoYoRadius.sheet)),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 42,
                    height: 4,
                    decoration: BoxDecoration(
                      color: GoYo.lineStrong.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    const SoftIconTile(icon: Icons.add_location_alt_rounded),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Add a new place',
                            style: GoYoType.heading,
                          ),
                          Text(
                            'Reviewed by an admin before going public',
                            style: GoYoType.caption,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                label('Name'),
                TextField(
                  controller: nameCtrl,
                  style: GoYoType.subtle.copyWith(color: GoYo.ink),
                  decoration: dec('What is this place called?'),
                ),
                label('Coordinates'),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: latCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true, signed: true),
                        style: GoYoType.subtle.copyWith(color: GoYo.ink),
                        decoration: dec('Latitude'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: lonCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true, signed: true),
                        style: GoYoType.subtle.copyWith(color: GoYo.ink),
                        decoration: dec('Longitude'),
                      ),
                    ),
                  ],
                ),
                label('Category'),
                // Chips made of the sheet, not of the page behind it.
                SoftGround(
                  floating: true,
                  child: SizedBox(
                  height: SoftChip.height + GoYoSpace.lg * 2,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,
                    padding: const EdgeInsets.symmetric(vertical: GoYoSpace.lg),
                    children: _categories.map((c) {
                      final selected = categoryId == c.id;
                      return Padding(
                        padding: const EdgeInsets.only(right: GoYoSpace.sm),
                        child: SoftChip(
                          label: c.name,
                          selected: selected,
                          illustration: CategoryIllustration.has(
                                  iconName: c.iconName, name: c.name)
                              ? CategoryIllustration(
                                  name: c.name, iconName: c.iconName)
                              : null,
                          onTap: () => setSheet(
                              () => categoryId = selected ? null : c.id),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                ),
                label('Entry cost'),
                SoftGround(
                  floating: true,
                  child: Row(
                  children: [false, true].map((paid) {
                    final selected = isPaid == paid;
                    return Padding(
                      padding: const EdgeInsets.only(right: GoYoSpace.sm),
                      child: SoftChip(
                        label: paid ? 'Paid' : 'Free',
                        icon: paid
                            ? Icons.attach_money_rounded
                            : Icons.money_off_rounded,
                        selected: selected,
                        onTap: () => setSheet(() => isPaid = paid),
                      ),
                    );
                  }).toList(),
                ),
                ),
                label('Opening hours (optional)'),
                Row(
                  children: [
                    SizedBox(
                      height: 26,
                      width: 44,
                      child: FittedBox(
                        fit: BoxFit.fill,
                        // Coloured by the app theme: the inline verdigris
                        // thumb was the light-ground weight in both modes.
                        child: Switch(
                          value: is24Hours,
                          onChanged: (v) => setSheet(() => is24Hours = v),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text('Open 24 hours',
                        style: GoYoType.strongSmall),
                  ],
                ),
                if (!is24Hours) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: SoftPressable(
                          onTap: () async {
                            final picked = await showTimePicker(
                                context: ctx, initialTime: TimeOfDay.now());
                            // Swiped away while the clock was up: setSheet
                            // would land on a disposed builder.
                            if (picked != null && ctx.mounted) {
                              setSheet(() => openTime = fmtTime(picked));
                            }
                          },
                          // A recessed well, like the text fields around it.
                          builder: (context, s) => SoftSurface(
                            depth: GoYoDepth.inset,
                            edge: true,
                            ring: s.focused ? GoYo.accent : null,
                            ringWidth: 2,
                            radius: GoYoRadius.control,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 13),
                            child: Row(
                              children: [
                                Icon(Icons.schedule_rounded,
                                    size: GoYoIconSize.small, color: GoYo.textMuted),
                                const SizedBox(width: 8),
                                Text(
                                  openTime ?? 'Opens',
                                  style: GoYoType.strongSmall.copyWith(color: openTime == null
                                        ? GoYo.textMuted
                                        : GoYo.ink),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SoftPressable(
                          onTap: () async {
                            final picked = await showTimePicker(
                                context: ctx, initialTime: TimeOfDay.now());
                            if (picked != null && ctx.mounted) {
                              setSheet(() => closeTime = fmtTime(picked));
                            }
                          },
                          // A recessed well, like the text fields around it.
                          builder: (context, s) => SoftSurface(
                            depth: GoYoDepth.inset,
                            edge: true,
                            ring: s.focused ? GoYo.accent : null,
                            ringWidth: 2,
                            radius: GoYoRadius.control,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 13),
                            child: Row(
                              children: [
                                Icon(Icons.schedule_rounded,
                                    size: GoYoIconSize.small, color: GoYo.textMuted),
                                const SizedBox(width: 8),
                                Text(
                                  closeTime ?? 'Closes',
                                  style: GoYoType.strongSmall.copyWith(color: closeTime == null
                                        ? GoYo.textMuted
                                        : GoYo.ink),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                label('Description'),
                TextField(
                  controller: descCtrl,
                  minLines: 2,
                  maxLines: 3,
                  maxLength: 300,
                  style: GoYoType.subtle.copyWith(color: GoYo.ink),
                  decoration: dec('What makes it worth visiting?'),
                ),
                label('Photo'),
                GestureDetector(
                  onTap: uploading
                      ? null
                      : () async {
                          final picked = await ImagePicker().pickImage(
                              source: ImageSource.gallery,
                              maxWidth: 1400,
                              imageQuality: 85);
                          // The sheet can be swiped away during the pick or
                          // the upload; setSheet on it then throws.
                          if (picked == null || !ctx.mounted) return;
                          setSheet(() => uploading = true);
                          try {
                            final req = http.MultipartRequest(
                              'POST',
                              Uri.parse(
                                  '${ApiConfig.baseUrl}/api/admin/upload'),
                            );
                            final bytes = await picked.readAsBytes();
                            req.files.add(http.MultipartFile.fromBytes(
                                'file', bytes,
                                filename: picked.name));
                            final res = await http.Response.fromStream(
                                await http.pinnedClient.send(req));
                            if (res.statusCode == 200) {
                              imageUrl = json.decode(res.body)['url'];
                            }
                          } catch (_) {}
                          if (ctx.mounted) setSheet(() => uploading = false);
                        },
                  child: Container(
                    height: 90,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: GoYo.surfaceInset,
                      borderRadius: BorderRadius.circular(GoYoRadius.control),
                      border: Border.all(color: GoYo.lineStrong),
                      image: imageUrl != null
                          ? DecorationImage(
                              image: NetworkImage(ApiConfig.mediaUrl(
                                      imageUrl,
                                      variant: ImageVariant.medium) ??
                                  ''),
                              fit: BoxFit.cover)
                          : null,
                    ),
                    child: uploading
                        ? Center(
                            child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: GoYo.accent)))
                        : (imageUrl == null
                            ? Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.add_a_photo_rounded,
                                        size: GoYoIconSize.small, color: GoYo.textMuted),
                                    const SizedBox(width: 8),
                                    Text('Add a photo (optional)',
                                        style: GoYoType.caption),
                                  ],
                                ),
                              )
                            : null),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: GoYo.ink,
                          side: BorderSide(color: GoYo.line, width: 1.5),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(GoYoRadius.control)),
                        ),
                        child: const Text('Cancel',
                            style: TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: FilledButton(
                        onPressed: submitting
                            ? null
                            : () {
                                final lat =
                                    double.tryParse(latCtrl.text.trim());
                                final lon =
                                    double.tryParse(lonCtrl.text.trim());
                                if (nameCtrl.text.trim().isEmpty) {
                                  _showSnack('Give the place a name.');
                                  return;
                                }
                                if (lat == null ||
                                    lon == null ||
                                    lat < -90 ||
                                    lat > 90 ||
                                    lon < -180 ||
                                    lon > 180) {
                                  _showSnack('Enter valid coordinates.');
                                  return;
                                }
                                setSheet(() => submitting = true);
                                Navigator.pop(ctx);
                                _submitPlace(
                                  lat: lat,
                                  lon: lon,
                                  name: nameCtrl.text.trim(),
                                  categoryId: categoryId,
                                  description: descCtrl.text.trim(),
                                  imageUrl: imageUrl,
                                  isPaid: isPaid,
                                  is24Hours: is24Hours,
                                  openingTime: is24Hours ? null : openTime,
                                  closingTime: is24Hours ? null : closeTime,
                                );
                              },
                        style: FilledButton.styleFrom(
                          backgroundColor: GoYo.verdigris,
                          foregroundColor: GoYo.abyss,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(GoYoRadius.control)),
                        ),
                        child: const Text('Submit for review',
                            style: TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _submitPlace({
    required double lat,
    required double lon,
    required String name,
    int? categoryId,
    String? description,
    String? imageUrl,
    bool isPaid = false,
    bool is24Hours = false,
    String? openingTime,
    String? closingTime,
  }) async {
    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/places'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'latitude': lat,
          'longitude': lon,
          'place_name': name,
          if (categoryId != null) 'category_ids': [categoryId],
          if (description != null && description.isNotEmpty)
            'description': description,
          if (imageUrl != null && imageUrl.isNotEmpty) 'image_url': imageUrl,
          'is_paid': isPaid,
          'is_24_hours': is24Hours,
          if (openingTime != null && openingTime.isNotEmpty)
            'opening_time': openingTime,
          if (closingTime != null && closingTime.isNotEmpty)
            'closing_time': closingTime,
          'created_by': _currentUserEmail,
        }),
      );
      if (response.statusCode == 200) {
        _showSnack(
            'Submitted for review! It shows on your map until the admin decides.');
        _fetchPlaces(force: true);
      } else {
        final error = json.decode(response.body);
        _showSnack(error['detail'] ?? 'Failed to add spot');
      }
    } catch (e) {
      _showSnack('Error adding spot');
    }
  }

  Future<void> _fetchUserRatings() async {
    if (_currentUserEmail.isEmpty) return;
    try {
      final response = await http.get(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/app/users/$_currentUserEmail/ratings',
        ),
      );
      if (response.statusCode == 200 && mounted) {
        final List<dynamic> data = json.decode(response.body);
        setState(() {
          _userRatings
            ..clear()
            ..addEntries(data.map((r) => MapEntry(
                r['place_id'] as int, (r['rating'] as num).toDouble())));
        });
      }
    } catch (e) {
      debugPrint("Error fetching user ratings: $e");
    }
  }

  /// Submits this user's rating; returns the place with the new average.
  Future<PlaceModel?> _ratePlace(int placeId, double rating) async {
    if (_currentUserEmail.isEmpty) {
      _showSnack('Sign in to rate places');
      return null;
    }
    try {
      final response = await http.post(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/app/places/$placeId/rate'
          '?rating=$rating&user_email=${Uri.encodeQueryComponent(_currentUserEmail)}',
        ),
      );
      if (response.statusCode == 200) {
        if (mounted) setState(() => _userRatings[placeId] = rating);
        _fetchPlaces(force: true);
        return PlaceModel.fromJson(json.decode(response.body));
      }
    } catch (e) {
      debugPrint("Error rating place: $e");
    }
    return null;
  }

  // ── Gamified completion ────────────────────────────────────────────────

  Future<void> _fetchProgress() async {
    if (_currentUserEmail.isEmpty) return;
    // Through ProgressSync, which Profile's refresh shares. This sent its own
    // GET on every open, the email pasted into the path unencoded, a second
    // before or after Profile asked the same thing. Its answer -- or a newer
    // one already applied by a claim or by Profile -- is read back from there.
    await ProgressSync.instance.refresh(_currentUserEmail);
    final progress = ProgressSync.instance;
    if (!mounted || !progress.hasData) return;
    setState(() {
      _userLevel = progress.level;
      _completedPlaceIds
        ..clear()
        ..addAll(progress.completedPlaceIds);
    });
  }

  /// Sends raw coordinates to the server, which alone decides whether the
  /// completion is legit (radius + anti-spoofing). Returns the claim payload
  /// on success, or null (with a user-facing snack) on rejection.
  Future<Map<String, dynamic>?> _claimVisit(PlaceModel place) async {
    if (_currentUserEmail.isEmpty) {
      _showSnack('Sign in to complete spots');
      return null;
    }
    // requireFine: completing a spot is checked against a 150 m geofence, and
    // an Approximate grant reports 1-3 km. Without this the fix came back
    // "fine", failed the geofence, and the traveller was told to move to open
    // sky about a problem that lives in Settings.
    final located = await getLocation(
        timeLimit: const Duration(seconds: 12), requireFine: true);
    if (!located.ok) {
      _showLocationDenial(located);
      return null;
    }
    final pos = located.position!;

    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/app/places/${place.id}/visit'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'user_email': _currentUserEmail,
          'lat': pos.latitude,
          'lon': pos.longitude,
          'accuracy_m': pos.accuracy,
        }),
      );
      // Decode AFTER the status check, and defensively.
      //
      // This used to decode first. A 500 answers with an HTML error page, so
      // json.decode threw a FormatException, which the catch below -- whose
      // comment says "No network (hill top, dead zone)" -- read as the phone
      // being offline. The claim was queued, the spot was ticked locally, and
      // the next sync got the server's rejection and quietly un-ticked it. The
      // traveller watched a green tick appear at the summit and vanish minutes
      // later with no explanation. A server that answers is not a dead zone.
      if (response.statusCode == 200) {
        final data = decodeJsonMap(response.body);
        if (data != null) {
          if (mounted) {
            setState(() {
              _completedPlaceIds.add(place.id);
              _userLevel = data['level'] ?? _userLevel;
            });
          }
          // The claim response carries the new totals — push them app-wide
          // immediately so the profile XP bar rises without any refetch.
          ProgressSync.instance.apply(data);
          return data;
        }
        _showSnack('Could not complete this spot');
        return null;
      }
      final detail = detailFrom(response.body);
      if (detail.contains('get within')) {
        // Too far from the spot: popup instead of a snack, so the
        // "stand within 150 meters" rule is unmissable.
        if (mounted) {
          await showStandCloserPopup(context,
              distanceLine: '${detail.split(' — ').first}.');
        }
      } else {
        _showSnack(detail.isNotEmpty ? detail : 'Could not complete this spot');
      }
      return null;
    } catch (e) {
      // No network (hill top, dead zone): store-and-forward. The GPS fix
      // came from satellites; evaluate the cached geofence locally, queue
      // the timestamped claim, and sync automatically when back online.
      final offline = await OfflineVisitQueue.instance.handleOffline(
          place: place, email: _currentUserEmail, pos: pos);
      final status = offline['status'];
      if (status == 'queued_offline') {
        if (mounted) setState(() => _completedPlaceIds.add(place.id));
        return offline; // sheet shows the offline confirmation
      }
      if (status == 'too_far' && mounted) {
        await showStandCloserPopup(context,
            distanceLine: 'You are ${offline['distance_m']} m away.');
      } else if (status == 'weak_gps') {
        _showSnack('GPS signal too weak — move to open sky and retry');
      }
    }
    return null;
  }

  /// Null when the photos could not be loaded (the sheet keeps what it has).
  Future<List<Map<String, dynamic>>?> _fetchPlacePhotos(int placeId) =>
      fetchVisitPhotos(placeId);

  /// Picks, crops and uploads a visit photo (server enforces 3/user).
  Future<bool> _uploadVisitPhoto(int placeId) =>
      addVisitPhoto(placeId, _currentUserEmail, _showSnack);

  /// The caller has already filled or emptied the bookmark. The store shows
  /// the change on every page and takes it back if the server refuses; its
  /// notify then un-does the card's bookmark through _onSavedSpotsChanged,
  /// and the open place sheet's because the sheet listens to the store too.
  /// This sent its own POST or DELETE and ignored a non-200 or a throw, so a
  /// refused save stayed filled. A guest's change goes to the device list,
  /// inside the store.
  Future<void> _toggleSavePlace(int placeId, bool shouldUnsave) async {
    final outcome = shouldUnsave
        ? await SavedSpotsStore.instance.unsave(placeId)
        : await SavedSpotsStore.instance.save(placeId);
    if (!outcome.ok) {
      _showSnack(shouldUnsave
          ? "Couldn't remove that spot. Try again."
          : "Couldn't save that spot. Try again.");
    }
  }

  void _showPlaceSheet(PlaceModel place) {
    // The spot popup lives in widgets/place_sheet.dart and is shared with
    // the itinerary route map — one popup, one set of rules.
    showPlaceSheet(
      context,
      place,
      PlaceSheetDeps(
        userEmail: _currentUserEmail,
        savedPlaceIds: _savedPlaceIds,
        completedPlaceIds: _completedPlaceIds,
        userRatings: _userRatings,
        userLevel: () => _userLevel,
        fetchPhotos: _fetchPlacePhotos,
        uploadPhoto: _uploadVisitPhoto,
        uploadPhotos: (c, placeId, slotsLeft) => addVisitPhotos(
            c, placeId, slotsLeft, _currentUserEmail, _showSnack),
        ratePlace: _ratePlace,
        claimVisit: _claimVisit,
        toggleSave: _toggleSavePlace,
        showSnack: _showSnack,
        onChanged: () => setState(() {}),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Dark status-bar icons in BOTH themes, like the route map.
    //
    // The app-wide style tracks the theme, which is right everywhere else and
    // wrong here: OpenStreetMap tiles are full-colour in both modes, so in
    // dark mode a white clock, white battery text and white icons sat on a
    // pale map with place labels bleeding through them. Measured on the
    // handset and unreadable. itinerary_map_page already solved exactly this,
    // for exactly this reason -- Explore never got the same treatment.
    _globe.calm = MediaQuery.disableAnimationsOf(context);
    _statusBarHeight = MediaQuery.paddingOf(context).top;
    _pinFrames.ensure(context);
    // Everything that decides which places cluster, and which fade. Most
    // builds change none of it, and then this costs one `==`.
    _clusters.update(
      (
        _places,
        _nearbyActive,
        _searchQuery,
        _searchRanks,
        _selectedCategory?.id,
        _minRating,
        _costFilter,
        _nearbyDistancesMi,
      ),
      _splitForClusters,
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _globeLightBar ? _globeStatusBar : const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
      body: Stack(
        children: [
          // Everything the sheet can cover (see UnderSheet).
          Positioned.fill(
            child: UnderSheet(
            sheet: _sheetController,
            slide: _slideAnimation,
            child: Stack(children: [
          // 1. Map (classic style tiles). Not painted while the globe covers
          // it; the Listener only watches the fingers for a pinch past the
          // floor, outside the gesture arena, so the map's own is untouched.
          Offstage(
            offstage: _globeCovers,
            child: Listener(
            onPointerDown: _onMapPointerDown,
            onPointerMove: _onMapPointerMove,
            onPointerUp: _onMapPointerUp,
            onPointerCancel: _onMapPointerCancel,
            child: RepaintBoundary(
            child: FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: const LatLng(54.5, -2.0),
              initialZoom: 6.0,
              minZoom: GlobeConfig.floorZoom,
              maxZoom: 18.0,
              // Nothing stopped the camera leaving the world. Panning past the
              // poles or the antimeridian put the map into grey that no amount
              // of dragging came back from, because there are no tiles there
              // to come back to.
              cameraConstraint: CameraConstraint.contain(
                bounds: LatLngBounds(
                  const LatLng(-85.05, -180),
                  const LatLng(85.05, 180),
                ),
              ),
              onLongPress: _handleMapLongPress,
              onMapEvent: _onMapEvent,
              onPositionChanged: (position, hasGesture) {
                _onCameraChanged(position);
                if (hasGesture && _sheetController.isAttached) {
                  // Panning the map tucks the sheet down to its peek — never
                  // fully behind the nav bar — so it stays grabbable.
                  if (_sheetController.size > 0.22) {
                    _sheetController.animateTo(
                      0.2,
                      duration: GoYoMotion.settle,
                      curve: Curves.easeOut,
                    );
                  }
                }
              },
            ),
            children: [
              // Full-colour OpenStreetMap tiles in BOTH themes — blue
              // ocean, green parks, tinted roads, like the classic
              // Google-map look. No dark-mode inversion filter.
              TileLayer(
                // The Earth surface below the floor takes the same tiles
                // the same way (earth_tiles.dart), so the two match.
                urlTemplate: kOsmTileUrl,
                userAgentPackageName: kMapUserAgentPackage,
                // Disk-cache tiles as they're viewed, so anywhere already
                // looked at still paints with no signal.
                tileProvider: DiskCacheTileProvider(),
                // Without this a tile that fails once stays a transparent hole
                // for the rest of the session: Flutter's ImageCache remembers
                // the failure against the provider's key. Evicting it when the
                // tile leaves the viewport is what lets the next pan or zoom
                // try again.
                evictErrorTileStrategy: EvictErrorTileStrategy.notVisible,
                // Which tiles have landed, so the Earth surface leaves a
                // hand-back only once the map under it is the same picture.
                tileBuilder: _mapTiles.build,
              ),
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
              // Chosen again only for a new view or new clusters; within a
              // view a pan just moves the markers it has.
              ListenableBuilder(
                listenable:
                    Listenable.merge([_pinView, _clustersReady, _reveal]),
                builder: (_, _) => _spotLayers(),
              ),
              // "You are here" — drawn last so it sits above every spot pin.
              if (_myLocation != null) ...[
                // GPS accuracy halo. Clamped so a poor fix doesn't fill the
                // screen and a perfect one is still visible.
                CircleLayer(
                  circles: [
                    CircleMarker(
                      point: _myLocation!,
                      radius: (_myAccuracyM ?? 30).clamp(15.0, 250.0),
                      useRadiusInMeter: true,
                      color: GoYo.verdigris.withValues(alpha: 0.16),
                      borderColor: GoYo.accent.withValues(alpha: 0.45),
                      borderStrokeWidth: 1.5,
                    ),
                  ],
                ),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: _myLocation!,
                      width: 58,
                      height: 58,
                      alignment: Alignment.center,
                      child: _MyLocationPuck(imageUrl: _profileImageUrl),
                    ),
                  ],
                ),
              ],
            ],
          ),
          ),
          ),
          ),

          // 1b. The globe past the map's floor: over the map, inside the
          // sheet's clip, under the search bar and the buttons.
          Positioned.fill(
            child: GlobeView(
              controller: _globe,
              assets: _globeAssets,
              pins: _globeVisible ? _globePins() : const [],
              here: _myLocation,
              // The map's own pin and puck, drawn once into pictures. At the
              // floor no pin shows a photo (_photoPinMinZoom), so none here.
              pinPicture: (look) => _MapPin(
                saved: look.saved,
                pending: look.pending,
                dimmed: look.dimmed,
              ),
              puck: _myLocation == null
                  ? null
                  : _MyLocationPuck(imageUrl: _profileImageUrl),
              puckImage: _profileImageUrl.isEmpty
                  ? null
                  : NetworkImage(_profileImageUrl),
              onCreditTap: () => launchUrl(
                Uri.parse('https://www.openstreetmap.org/copyright'),
              ),
              onMarkerTap: (id) {
                final place = _places.where((p) => p.id == id).firstOrNull;
                if (place != null) _showPlaceSheet(place);
              },
              onClusterTap: _flyToCluster,
              listCover: _sheetCover,
              restTop: _mapButtonsTop(context),
              restBottom: MediaQuery.sizeOf(context).height * _sheetRestSize,
            ),
          ),

          // 2. Search bar + category chips
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        GoYoSpace.xl, _overlayTop, GoYoSpace.xl, 0),
                    // Capped on a tablet, where the field ran ~1000 dp from
                    // its icon to its end. The chips keep the full width.
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                            maxWidth: GoYoLayout.searchMaxWidth),
                        child: _buildSearchBar(),
                      ),
                    ),
                  ),
                  // The chip row carries its own shadow room above and below.
                  const SizedBox(height: GoYoSpace.xs),
                  _buildCategoryChips(),
                ],
              ),
            ),
          ),

          // 3. Map action buttons — placed under the overlay rather than at a
          // fixed offset: the chips grow with the text size, and a hard-coded
          // `top: 160` had them sliding under the chip row on large text.
          Positioned(
            right: GoYoSpace.lg,
            top: _mapButtonsTop(context),
            child: Column(
              children: [
                SoftIconButton(
                  icon: _myLocation == null
                      ? Icons.my_location_rounded
                      : Icons.gps_fixed_rounded,
                  tooltip: 'My location  ·  hold to fit all spots',
                  onPressed: _goToMyLocation,
                  onLongPress: _fitAllSpots,
                  floating: true,
                  busy: _locating,
                  active: _myLocation != null,
                ),
                const SizedBox(height: GoYoSpace.sm),
                SoftIconButton(
                  icon: Icons.add_rounded,
                  tooltip: 'Zoom in',
                  floating: true,
                  onPressed: () => _zoom(1),
                ),
                const SizedBox(height: GoYoSpace.sm),
                SoftIconButton(
                  icon: Icons.remove_rounded,
                  tooltip: 'Zoom out',
                  floating: true,
                  onPressed: () => _zoom(-1),
                ),
              ],
            ),
          ),

            ]),
            ),
          ),

          // 4. Draggable places sheet
          AnimatedBuilder(
            animation: _slideAnimation,
            builder: (context, child) {
              return FractionalTranslation(
                translation: Offset(0.0, 1.0 - _slideAnimation.value),
                child: child,
              );
            },
            child: Builder(builder: (context) {
              final restSize = _sheetRestSize;
              return DraggableScrollableSheet(
              controller: _sheetController,
              initialChildSize: restSize,
              // Peek height keeps the drag handle + title above the floating
              // nav bar so the sheet can always be grabbed and pulled back up.
              minChildSize: 0.2,
              maxChildSize: 1.0,
              snap: true,
              snapSizes: _snapSizesFor(restSize),
              builder:
                  (BuildContext context, ScrollController scrollController) {
                // For a hold on the tab, which scrolls the list back up.
                _listScroll = scrollController;
                // In nearby mode the server already filtered to the radius and
                // sorted by rating (distance tiebreak) — keep its order.
                // Otherwise the closest search match leads, then rating.
                final displayPlaces = _nearbyActive
                    ? _nearbyPlaces.where(_matchesFilters).toList()
                    : (_places.where(_matchesFilters).toList()
                      ..sort((a, b) =>
                          compareSearchOrder(a, b, _searchRanks)));
                // Side by side on a tablet, never narrower than a phone's card.
                final columns = GoYoLayout.spotColumns(
                    MediaQuery.sizeOf(context).width - GoYoSpace.xl * 2);

                // The list is a second page of soft cards, so the sheet is
                // made of the ground rather than of a floating panel.
                return SoftSheet(
                  fill: true,
                  onGround: true,
                  handle: false,
                  padding: EdgeInsets.zero,
                  child: RefreshIndicator(
                    key: _pullKey,
                    color: GoYo.accent,
                    onRefresh: () => _fetchPlaces(force: true),
                    child: ListView(
                      controller: scrollController,
                      physics: const AlwaysScrollableScrollPhysics(),
                      // Bottom inset clears the floating nav bar so the last
                      // places aren't hidden behind it when fully expanded.
                      padding: const EdgeInsets.fromLTRB(
                          GoYoSpace.xl, 0, GoYoSpace.xl, 110),
                      children: [
                        GestureDetector(
                          onTap: () {
                            if (_sheetController.isAttached &&
                                _sheetController.size < restSize) {
                              _sheetController.animateTo(
                                restSize,
                                duration: GoYoMotion.settle,
                                curve: Curves.easeOut,
                              );
                            }
                          },
                          behavior: HitTestBehavior.opaque,
                          child: Column(
                            children: [
                              const SizedBox(height: GoYoSpace.md),
                              Center(
                                child: Container(
                                  width: 42,
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: GoYo.lineStrong.withValues(alpha: 0.5),
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              ),
                              const SizedBox(height: GoYoSpace.lg),
                              Row(
                                children: [
                                  Expanded(
                                    child: SoftSectionHeader(
                                      title: _nearbyActive
                                          ? 'In $_nearbyLabel'
                                          : 'Top Places to Visit',
                                    ),
                                  ),
                                  if (_nearbyActive) ...[
                                    const SoftPill(
                                        label: 'Top rated',
                                        tone: SoftTone.accent),
                                    const SizedBox(width: GoYoSpace.sm),
                                  ],
                                  SoftPill(
                                      label: countLabel(displayPlaces.length, 'spot')),
                                ],
                              ),
                              const SizedBox(height: GoYoSpace.lg),
                            ],
                          ),
                        ),
                        if (displayPlaces.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 40),
                            child: Column(
                              children: [
                                const SoftIconTile(
                                  icon: Icons.search_off_rounded,
                                  tone: SoftTone.neutral,
                                  size: 56,
                                ),
                                const SizedBox(height: GoYoSpace.md),
                                Text(
                                  _searchFailed
                                      ? "Couldn't search just now — check "
                                          'your connection and try again.'
                                      : _nearbyActive
                                          ? 'No spots in $_nearbyLabel yet.'
                                          : (_places.isEmpty
                                              ? (_placesLoadFailed
                                                  ? "Couldn't load spots — "
                                                      'check your connection.'
                                                  : 'No places on the map yet.')
                                              // Only the exact search ran: the
                                              // typo check could not be asked,
                                              // which is not "no match".
                                              : (_fuzzyFailed &&
                                                      _searchQuery
                                                          .trim()
                                                          .isNotEmpty
                                                  ? 'No exact matches, and we '
                                                      "couldn't check for typos "
                                                      '— check your connection.'
                                                  : 'No places match your search.')),
                                  textAlign: TextAlign.center,
                                  style: GoYoType.subtle,
                                ),
                              ],
                            ),
                          )
                        else ...[
                          if (columns == 1)
                            ...displayPlaces
                                .take(_listVisible)
                                .map((place) => _buildPlaceCard(place))
                          else
                            for (final row in spotRows(
                                displayPlaces.take(_listVisible).toList(),
                                columns))
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (var i = 0; i < columns; i++) ...[
                                    if (i > 0)
                                      const SizedBox(width: GoYoSpace.lg),
                                    // A short last row keeps its empty cells,
                                    // so its cards match the rows above.
                                    Expanded(
                                      child: i < row.length
                                          ? _buildPlaceCard(row[i])
                                          : const SizedBox.shrink(),
                                    ),
                                  ],
                                ],
                              ),
                          if (displayPlaces.length > _listVisible)
                            Padding(
                              padding: const EdgeInsets.only(top: GoYoSpace.xs),
                              // Centred and capped under a tablet's grid, as
                              // the search field is; a phone never meets it.
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                      maxWidth: GoYoLayout.searchMaxWidth),
                                  child: SoftButton.secondary(
                                    label: 'Show more '
                                        '(${displayPlaces.length - _listVisible} left)',
                                    compact: true,
                                    expand: true,
                                    onPressed: () => setState(
                                        () => _listVisible += _listPageSize),
                                  ),
                                ),
                              ),
                            ),
                        ],
                        const SizedBox(height: 100),
                      ],
                    ),
                  ),
                );
              },
            );
            }),
          ),
        ],
      ),
      ),
    );
  }

  /// Rating filter picker for the search bar: any / 3★ / 4★ / 4.5★ & up.
  void _showRatingFilterSheet() {
    const ratingOptions = [0.0, 3.0, 4.0, 4.5];
    const costOptions = [
      ('any', 'Any cost', Icons.all_inclusive_rounded),
      ('free', 'Free entry', Icons.money_off_rounded),
      ('paid', 'Paid entry', Icons.attach_money_rounded),
    ];
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SoftSheet(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Filters',
                        style: GoYoType.heading,
                      ),
                    ),
                    if (_minRating > 0 || _costFilter != 'any')
                      SoftButton.tertiary(
                        label: 'Clear all',
                        compact: true,
                        onPressed: () {
                          setState(() {
                            _minRating = 0;
                            _costFilter = 'any';
                            _resetListWindow();
                          });
                          setSheet(() {});
                        },
                      ),
                  ],
                ),
                const SizedBox(height: GoYoSpace.sm),
                Text('MINIMUM RATING', style: GoYoType.label),
                const SizedBox(height: GoYoSpace.sm),
                for (final opt in ratingOptions)
                  Padding(
                    padding: const EdgeInsets.only(bottom: GoYoSpace.xs),
                    child: SoftPressable(
                    selected: _minRating == opt,
                    onTap: () {
                      setState(() {
                        _minRating = opt;
                        _resetListWindow();
                      });
                      setSheet(() {});
                    },
                    builder: (context, s) => SoftSurface(
                      // Unselected rows sit flush with the sheet; the chosen
                      // one sinks in and takes the ring.
                      depth: GoYoDepth.flat,
                      color: _minRating == opt ? null : Colors.transparent,
                      selected: _minRating == opt,
                      lite: true,
                      ring: s.focused ? GoYo.accent : null,
                      radius: GoYoRadius.control,
                      padding: const EdgeInsets.symmetric(
                          horizontal: GoYoSpace.md, vertical: GoYoSpace.md),
                      child: Row(
                        children: [
                          if (opt == 0)
                            Icon(Icons.star_border_rounded,
                                size: GoYoIconSize.regular, color: GoYo.textMuted)
                          else
                            const Icon(Icons.star_rounded,
                                size: GoYoIconSize.regular, color: GoYo.brass),
                          const SizedBox(width: GoYoSpace.md),
                          Expanded(
                            child: Text(
                              opt == 0
                                  ? 'Any rating'
                                  : '${opt.toStringAsFixed(opt % 1 == 0 ? 0 : 1)} stars & up',
                              style: GoYoType.strong.copyWith(
                                  color: _minRating == opt
                                      ? GoYo.accent
                                      : GoYo.ink),
                            ),
                          ),
                          if (_minRating == opt)
                            Icon(Icons.check_circle_rounded,
                                size: GoYoIconSize.regular, color: GoYo.accent),
                        ],
                      ),
                    ),
                    ),
                  ),
                const SizedBox(height: GoYoSpace.md),
                Text('ENTRY COST', style: GoYoType.label),
                const SizedBox(height: GoYoSpace.sm),
                Row(
                  children: [
                    for (final (value, label, icon) in costOptions) ...[
                      Expanded(
                        child: SoftPressable(
                          selected: _costFilter == value,
                          onTap: () {
                            setState(() {
                              _costFilter = value;
                              _resetListWindow();
                            });
                            setSheet(() {});
                          },
                          builder: (context, s) => SoftSurface(
                            radius: GoYoRadius.control,
                            pressed: s.pressed,
                            selected: _costFilter == value,
                            ring: s.focused ? GoYo.accent : null,
                            padding: const EdgeInsets.symmetric(
                                vertical: GoYoSpace.md),
                            child: Column(
                              children: [
                                Icon(icon,
                                    size: GoYoIconSize.regular,
                                    color: _costFilter == value
                                        ? GoYo.accent
                                        : GoYo.textMuted),
                                const SizedBox(height: GoYoSpace.xs),
                                Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoYoType.strongSmall.copyWith(
                                    color: _costFilter == value
                                        ? GoYo.accent
                                        : GoYo.ink,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (value != 'paid') const SizedBox(width: GoYoSpace.sm),
                    ],
                  ],
                ),
              ],
            ),
        ),
      ),
    );
  }

  /// Where the sheet rests: far enough up that the first card clears the
  /// floating nav bar, which on a tall phone is the old 0.4 (QA A-12).
  double get _sheetRestSize => placesSheetRestSize(
        screenHeight: MediaQuery.sizeOf(context).height,
        barClearance: _navBarClearance,
        textScaleFactor: MediaQuery.textScalerOf(context).scale(14) / 14,
      );

  /// The room the floating nav bar keeps at the bottom.
  ///
  /// Not the body's bottom padding alone: Scaffold zeroes that while the
  /// keyboard is up, and the sheet would jump down the moment the traveller
  /// tapped search. The bar's own height over the gesture inset does not move.
  double get _navBarClearance {
    final padding = MediaQuery.paddingOf(context).bottom;
    final overGestures =
        MediaQuery.viewPaddingOf(context).bottom + kFloatingNavBarRoom;
    return padding > overGestures ? padding : overGestures;
  }

  /// One list per resting place, so the sheet is not told its snap points
  /// changed on every rebuild: DraggableScrollableSheet compares them by
  /// identity and re-snaps when they differ, which cancels a drag in progress.
  List<double> _snapSizesFor(double rest) {
    if (_snapRest != rest) {
      _snapRest = rest;
      _snapSizes = [rest];
    }
    return _snapSizes!;
  }

  double? _snapRest;
  List<double>? _snapSizes;

  static const double _overlayTop = 10;
  static const double _searchBarHeight = 54;

  /// The category row: chips plus shadow room above and below, grown with
  /// the text size so large text does not clip the chips.
  double _chipRowHeight(BuildContext context) {
    final scale =
        MediaQuery.textScalerOf(context).scale(GoYoSpace.lg) / GoYoSpace.lg;
    return SoftChip.height * scale + GoYoSpace.lg * 2;
  }

  /// Where the map buttons start: just below the search overlay, whatever
  /// height the overlay has grown to.
  double _mapButtonsTop(BuildContext context) =>
      MediaQuery.paddingOf(context).top +
      _overlayTop +
      _searchBarHeight +
      GoYoSpace.xs +
      (_categories.isEmpty ? GoYoSpace.lg : _chipRowHeight(context));

  Widget _buildSearchBar() {
    return SizedBox(
      height: _searchBarHeight,
      child: SoftSurface(
      depth: GoYoDepth.floating,
      radius: GoYoRadius.card,
      padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.lg),
      child: Row(
        children: [
          Icon(Icons.search_rounded,
              color: GoYo.accent, size: GoYoIconSize.regular),
          const SizedBox(width: GoYoSpace.md),
          Expanded(
            child: TextField(
              controller: _searchController,
              textInputAction: TextInputAction.search,
              onChanged: (value) {
                setState(() {
                  _searchQuery = value;
                  _fuzzyFailed = false; // a new question, not yet unanswered
                  if (value.trim().isEmpty) _searchRanks = null;
                  _resetListWindow();
                  if (_nearbyActive) _clearNearby();
                });
                _scheduleFuzzySearch(value);
              },
              onSubmitted: _searchNearby,
              decoration: InputDecoration(
                hintText: 'Search places, or a city + enter…',
                border: InputBorder.none,
                isCollapsed: true,
                hintStyle: GoYoType.body.copyWith(color: GoYo.textMuted),
              ),
              style: GoYoType.strong,
            ),
          ),
          // Filters (rating + entry cost): tinted when active, shows the
          // chosen minimum and/or Free/Paid.
          Builder(builder: (context) {
            final filterActive = _minRating > 0 || _costFilter != 'any';
            final ratingText =
                _minRating.toStringAsFixed(_minRating % 1 == 0 ? 0 : 1);
            final labelParts = <String>[
              if (_minRating > 0) '$ratingText★+',
              if (_costFilter == 'free') 'Free',
              if (_costFilter == 'paid') 'Paid',
            ];
            // Spoken, not drawn: "4★+" reads as "4 black star plus".
            final spoken = <String>[
              if (_minRating > 0) '$ratingText stars and up',
              if (_costFilter == 'free') 'free entry',
              if (_costFilter == 'paid') 'paid entry',
            ];
            return SoftPressable(
              onTap: _showRatingFilterSheet,
              selected: filterActive,
              semanticLabel: spoken.isEmpty
                  ? 'Filters'
                  : 'Filters: ${spoken.join(', ')}',
              builder: (context, s) => SoftSurface(
                depth: GoYoDepth.flat,
                // An active filter is a selected state: tint, ring and accent,
                // so it reads at a glance over any map tile.
                color: filterActive
                    ? Color.alphaBlend(
                        GoYo.verdigris.withValues(alpha: 0.14),
                        GoYo.floatSurface)
                    : Colors.transparent,
                ring: filterActive || s.focused ? GoYo.accent : null,
                ringWidth: s.focused ? 2 : 1.5,
                radius: GoYoRadius.chip,
                padding: const EdgeInsets.symmetric(
                    horizontal: GoYoSpace.sm, vertical: GoYoSpace.xs + 1),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.tune_rounded,
                        size: GoYoIconSize.regular,
                        color:
                            filterActive ? GoYo.accent : GoYo.textMuted),
                    if (labelParts.isNotEmpty) ...[
                      const SizedBox(width: GoYoSpace.xs),
                      Text(
                        labelParts.join(' · '),
                        style: GoYoType.strongSmall.copyWith(color: GoYo.accent),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }),
          const SizedBox(width: GoYoSpace.xs),
          if (_nearbyLoading)
            SizedBox(
              width: 18,
              height: 18,
              child:
                  CircularProgressIndicator(strokeWidth: 2, color: GoYo.accent),
            )
          else if (_searchQuery.isNotEmpty || _nearbyActive)
            SoftPressable(
              onTap: () {
                _searchController.clear();
                _searchDebounce?.cancel();
                setState(() {
                  _searchQuery = '';
                  _searchRanks = null;
                });
                _clearNearby();
              },
              semanticLabel: 'Clear search',
              builder: (context, s) => Padding(
                // A 28px mark with a 40px target around it.
                padding: const EdgeInsets.all(6),
                child: SizedBox(
                  width: 28,
                  height: 28,
                  child: SoftSurface(
                    depth: GoYoDepth.inset,
                    lite: true,
                    radius: GoYoRadius.pill,
                    ring: s.focused ? GoYo.accent : null,
                    child: Center(
                      child: Icon(Icons.close_rounded,
                          size: GoYoIconSize.small, color: GoYo.ink),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      ),
    );
  }

  Widget _buildCategoryChips() {
    if (_categories.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: _chipRowHeight(context),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        // The pills' shade falls further than the row's gutter; unclipped it
        // fades out over the map instead of ending in a straight line.
        clipBehavior: Clip.none,
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.xl, vertical: GoYoSpace.lg),
        itemCount: _categories.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: GoYoSpace.sm),
        itemBuilder: (context, index) {
          final isAll = index == 0;
          final cat = isAll ? null : _categories[index - 1];
          final selected =
              isAll ? _selectedCategory == null : _selectedCategory?.id == cat!.id;
          final hasArt = isAll ||
              CategoryIllustration.has(iconName: cat!.iconName, name: cat.name);
          return SoftChip(
            label: isAll ? 'All' : cat!.name,
            semanticLabel: isAll ? 'All categories' : 'Filter: ${cat!.name}',
            // Floating pills over the map, drawn to the map-chip reference: the
            // selected one gone in behind a raised rim, the rest raised.
            floating: true,
            pressedIn: true,
            selected: selected,
            illustration: !hasArt
                ? null
                : CategoryIllustration(
                    name: isAll ? 'All' : cat!.name,
                    iconName: isAll ? 'all' : cat!.iconName,
                  ),
            // Tapping the active category again clears back to "All".
            onTap: () => setState(() {
              _selectedCategory = (selected || isAll) ? null : cat;
              _resetListWindow();
            }),
          );
        },
      ),
    );
  }

  Widget _buildPlaceCard(PlaceModel place) {
    final isSaved = _savedPlaceIds.contains(place.id);
    final distanceMi = _nearbyActive ? _nearbyDistancesMi[place.id] : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: GoYoSpace.lg),
      child: SoftPressable(
      onTap: () => _showPlaceSheet(place),
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.card,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        // The photo is clipped inside the surface, so its shadow survives.
        // Only there: a second clip of its own, to the same corners, doubled
        // the list's late frames while scrolling.
        clipChild: true,
        child: Stack(
          children: [
            place.imageUrl != null && place.imageUrl!.isNotEmpty
                ? PlaceImage(
                    path: place.imageUrl,
                    size: ImageVariant.medium,
                    height: kSpotCardPhotoHeight,
                    width: double.infinity,
                  )
                : Container(
                    height: kSpotCardPhotoHeight,
                    width: double.infinity,
                    color: GoYo.surfaceInset,
                    child: Icon( // ignore: soft-depth -- placeholder art in a 190px photo slot
                        Icons.landscape_rounded,
                        size: 44, color: GoYo.textMuted),
                  ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(GoYoRadius.card),
                  gradient: LinearGradient(
                    begin: Alignment.center,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      GoYo.abyss.withValues(alpha: 0.82),
                    ],
                  ),
                ),
              ),
            ),
            // Rating + distance pills (top-left)
            Positioned(
              top: 12,
              left: 12,
              child: Row(
                children: [
                  if (place.hasRating)
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 5),
                      decoration: BoxDecoration(
                        color: GoYo.floatSurface.withValues(alpha: 0.94),
                        borderRadius: BorderRadius.circular(GoYoRadius.card),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.star_rounded,
                              color: GoYo.brass, size: GoYoIconSize.small),
                          const SizedBox(width: 3),
                          Text(
                            place.rating.toStringAsFixed(1),
                            style: GoYoType.strongSmall,
                          ),
                        ],
                      ),
                    ),
                  if (distanceMi != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 5),
                      decoration: BoxDecoration(
                        color: GoYo.verdigris.withValues(alpha: 0.94),
                        borderRadius: BorderRadius.circular(GoYoRadius.card),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // The brand dark on the verdigris fill, in both
                          // themes. GoYo.ink flips to near-white in dark mode,
                          // which put the distance at 2.2:1 on this pill.
                          const Icon(Icons.near_me_rounded,
                              color: GoYo.abyss, size: GoYoIconSize.small),
                          const SizedBox(width: 3),
                          Text(
                            '${distanceMi.toStringAsFixed(1)} mi',
                            style: GoYoType.strongSmall.copyWith(color: GoYo.abyss),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            // Save button (top-right)
            Positioned(
              top: GoYoSpace.sm,
              right: GoYoSpace.sm,
              child: SoftIconButton(
                icon: isSaved
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_outline_rounded,
                tooltip: isSaved ? 'Remove from saved' : 'Save spot',
                // Over the photo: a floating disc, filled once saved.
                floating: true,
                filled: isSaved,
                circle: true,
                size: 40,
                onPressed: () {
                  final nextSaved = !isSaved;
                  setState(() {
                    if (nextSaved) {
                      _savedPlaceIds.add(place.id);
                    } else {
                      _savedPlaceIds.remove(place.id);
                    }
                  });
                  _toggleSavePlace(place.id, !nextSaved);
                },
              ),
            ),
            // Title + categories (bottom)
            Positioned(
              left: 14,
              right: 14,
              bottom: 12,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    place.placeName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoYoType.heading.copyWith(color: Colors.white),
                  ),
                  if ((place.categories ?? []).isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      children: place.categories!.take(3).map((c) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(GoYoRadius.card),
                          ),
                          child: Text(
                            c.name,
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

/// "You are here" puck: the traveller's profile photo in a teal-ringed circle,
/// sitting on the map at their live position. Falls back to a person glyph
/// when there's no avatar (guests, or an account with no photo yet).
class _MyLocationPuck extends StatelessWidget {
  final String imageUrl;

  const _MyLocationPuck({required this.imageUrl});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 46,
        height: 46,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: GoYo.accent,
          // White collar lifts the puck off busy map tiles.
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: [
            BoxShadow( // ignore: soft-depth -- map art: the puck's drop onto tiles
              color: GoYo.abyss.withValues(alpha: 0.35),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: ClipOval(
          child: imageUrl.isEmpty
              ? _fallback()
              : Image.network(
                  imageUrl,
                  fit: BoxFit.cover,
                  width: 40,
                  height: 40,
                  errorBuilder: (_, _, _) => _fallback(),
                  loadingBuilder: (context, child, progress) =>
                      progress == null ? child : _fallback(),
                ),
        ),
      ),
    );
  }

  Widget _fallback() => Container(
        color: GoYo.accent,
        child: const Icon(Icons.person_rounded, color: Colors.white, size: GoYoIconSize.large),
      );
}

/// Modern map pin.
/// The frame of a spot's pin: navy with a place mark, or once saved the teal
/// bookmark. It is drawn into pictures, for the map ([PinFrames], which lays
/// the place's photo in the head) and for the globe, where no pin has one.
class _MapPin extends StatelessWidget {
  final bool saved;
  final bool dimmed;

  /// Awaiting admin review — amber pin, visible only to the submitter.
  final bool pending;

  const _MapPin(
      {required this.saved,
      required this.dimmed,
      this.pending = false});

  @override
  Widget build(BuildContext context) {
    final color = pending ? GoYo.brass : (saved ? GoYo.accent : GoYo.abyss);

    Widget head;
    if (saved) {
      head = const Icon( // ignore: soft-depth -- map art, sized to the 38px pin head
        Icons.bookmark_rounded,
        color: Colors.white,
        size: 18,
      );
    } else {
      head = const Icon( // ignore: soft-depth -- map art, sized to the 38px pin head
        Icons.place_rounded,
        color: GoYo.verdigris,
        size: 18,
      );
    }

    final pin = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: [
              BoxShadow( // ignore: soft-depth -- map art: the pin's drop onto tiles
                color: GoYo.abyss.withValues(alpha: 0.35),
                blurRadius: 6,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: head,
        ),
        CustomPaint(
          size: const Size(12, 8),
          painter: _PinTailPainter(color: color),
        ),
      ],
    );

    if (dimmed) {
      return Opacity(opacity: 0.3, child: pin);
    }
    return pin;
  }
}

class _PinTailPainter extends CustomPainter {
  final Color color;
  const _PinTailPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, paint);
    // white outline on the sides for continuity with the ring
    final border = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawLine(Offset(0, 0), Offset(size.width / 2, size.height), border);
    canvas.drawLine(
        Offset(size.width, 0), Offset(size.width / 2, size.height), border);
  }

  @override
  bool shouldRepaint(covariant _PinTailPainter oldDelegate) =>
      oldDelegate.color != color;
}
