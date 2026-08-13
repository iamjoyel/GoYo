import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'api_config.dart';
import 'app_theme.dart';
import 'models/place_model.dart';
import 'offline_maps_page.dart';
import 'services/api_cache.dart';
import 'services/app_sync.dart';
import 'services/guest_store.dart';
import 'services/offline_store.dart';
import 'services/offline_visit_queue.dart';
import 'services/tile_cache.dart';
import 'widgets/place_sheet.dart';
import 'widgets/safe_map_camera.dart';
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
      distances: {
        for (final r in results)
          (r['id'] as int):
              ((r['distance']?['value'] ?? 0) as num).toDouble(),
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

class ExplorePage extends StatefulWidget {
  const ExplorePage({super.key});

  @override
  State<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends State<ExplorePage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final MapController _mapController = MapController();
  final DraggableScrollableController _sheetController =
      DraggableScrollableController();

  late final AnimationController _slideController;
  late final Animation<double> _slideAnimation;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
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
  final Set<int> _savedPlaceIds = {};
  // This user's own submitted ratings (place_id -> stars).
  final Map<int, double> _userRatings = {};
  // Places this user has completed (visited in real life).
  final Set<int> _completedPlaceIds = {};
  int _userLevel = 0;
  Timer? _refreshTimer;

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
  static const int _listPageSize = 20;
  int _listVisible = 20;
  void _resetListWindow() => _listVisible = _listPageSize;

  bool _matchesFilters(PlaceModel place) {
    final isCategoryMatch = _selectedCategory == null ||
        (place.categories?.any((c) => c.id == _selectedCategory!.id) ?? false);
    final isRatingMatch = _minRating == 0 || place.rating >= _minRating;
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
    final isSearchMatch = matchesTokenPrefixSearch(place, _searchQuery);
    return isSearchMatch && isCategoryMatch && isRatingMatch && isCostMatch;
  }

  Future<void> _searchNearby(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    setState(() => _nearbyLoading = true);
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
        _showSnack('Location search failed. Please try again.');
      }
    } catch (e) {
      debugPrint('Nearby search error: $e');
      _showSnack('Location search failed. Check your connection.');
    } finally {
      if (mounted) setState(() => _nearbyLoading = false);
    }
  }

  void _clearNearby() {
    setState(() {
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
      duration: const Duration(milliseconds: 250),
    );
    _slideAnimation = CurvedAnimation(
      parent: _slideController,
      curve: Easing.legacyDecelerate,
    );
    _slideController.forward();

    WidgetsBinding.instance.addObserver(this);
    // Live updates: react instantly when another page changes saved spots.
    SavedSpotsSync.instance.addListener(_onSavedSpotsSync);
    // Deep links from the home page (highlight/destination taps, chips).
    ExploreFocus.instance.addListener(_consumeExploreFocus);
    _fetchCategories();
    _fetchPlaces();
    _loadUserData();
    _startAutoRefresh();
  }

  void _onSavedSpotsSync() {
    if (mounted) _fetchSavedPlaces();
  }

  /// Fulfil a pending home-page request: jump to a spot (map + sheet) or
  /// pre-select a category. Requests stay pending until the data needed to
  /// honour them (places/categories) has loaded.
  void _consumeExploreFocus() {
    if (!mounted) return;
    final focus = ExploreFocus.instance;

    if (focus.pendingPlaceId != null && _places.isNotEmpty) {
      final id = focus.pendingPlaceId!;
      final match = _places.where((p) => p.id == id).toList();
      if (match.isNotEmpty) {
        focus.takePlace();
        final place = match.first;
        setState(() {
          // Clear filters that could hide the spot.
          _searchQuery = '';
          _searchController.clear();
          _selectedCategory = null;
          _clearNearby();
        });
        _mapController.moveSafe(LatLng(place.latitude, place.longitude), 15,
            context: 'place-focus');
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showPlaceSheet(place);
        });
      } else {
        // Unknown id (deleted/rejected spot) — drop the request.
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
    _refreshTimer?.cancel();
    _refreshTimer = null;
    ExploreFocus.instance.removeListener(_consumeExploreFocus);
    SavedSpotsSync.instance.removeListener(_onSavedSpotsSync);
    WidgetsBinding.instance.removeObserver(this);
    _slideController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadUserData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email') ?? '';
      // Avatar for the "you are here" puck. Stored relative for local uploads,
      // absolute for provider photos — same resolution as the nav bar.
      var avatar = prefs.getString('profile_image_url') ?? '';
      if (avatar.startsWith('/')) avatar = '${ApiConfig.baseUrl}$avatar';
      if (!mounted) return;
      setState(() {
        _currentUserEmail = email;
        _profileImageUrl = avatar;
      });
      _fetchSavedPlaces();
      _fetchUserRatings();
      _fetchProgress();
    } catch (e) {
      debugPrint("Error loading user data: $e");
    }
  }

  Future<void> _fetchSavedPlaces() async {
    try {
      if (_currentUserEmail.isEmpty) {
        // Guest: saved spots live on this device only.
        final ids = await GuestStore.savedPlaceIds();
        if (!mounted) return;
        setState(() {
          _savedPlaceIds
            ..clear()
            ..addAll(ids);
        });
        return;
      }
      final response = await http.get(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/app/users/$_currentUserEmail/saved-places',
        ),
      );
      if (response.statusCode == 200 && mounted) {
        final List<dynamic> data = json.decode(response.body);
        setState(() {
          _savedPlaceIds.clear();
          _savedPlaceIds.addAll(data.cast<int>());
        });
      }
    } catch (e) {
      debugPrint("Error fetching saved places: $e");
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

  Future<void> _fetchPlaces({bool force = false}) async {
    try {
      // Sending the email brings back the user's own pending submissions,
      // which show on their map (amber pins) while awaiting review.
      final emailParam = _currentUserEmail.isNotEmpty
          ? '?email=${Uri.encodeComponent(_currentUserEmail)}'
          : '';
      // Stale-while-revalidate: the map paints from cache immediately;
      // a background refresh (past half-TTL) updates the pins in place.
      final body = await ApiCache.instance.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/places$emailParam'),
        ttl: const Duration(minutes: 2),
        persist: true,
        force: force,
        onRefresh: _applyPlaces,
      );
      if (body != null && mounted) {
        _applyPlaces(body);
        // A home-page deep link may have arrived before places loaded.
        _consumeExploreFocus();
      }
    } catch (e) {
      debugPrint("Error fetching places: $e");
    }
    // Offline fallback: if the network gave us nothing, show spots from any
    // area the traveller downloaded for offline use.
    if (mounted && _places.isEmpty) {
      await _loadOfflinePlaces();
    }
  }

  Future<void> _loadOfflinePlaces() async {
    try {
      final rows = await OfflineStore.instance.allPlacesJson();
      if (rows.isNotEmpty && mounted) {
        setState(() {
          _places = rows.map((j) => PlaceModel.fromJson(j)).toList();
        });
        _consumeExploreFocus();
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _fetchPlaces();
      _fetchSavedPlaces();
    }
  }

  void _startAutoRefresh() {
    _refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) {
        _fetchPlaces();
      }
    });
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: GoYo.navy,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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
      if (!await Geolocator.isLocationServiceEnabled()) {
        _showSnack('Turn on location services to see where you are');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied) {
        _showSnack('Location permission is needed to show your position');
        return;
      }
      if (permission == LocationPermission.deniedForever) {
        _showSnack('Location is blocked for GoYo — enable it in Settings');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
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
            duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
      }
    } catch (_) {
      _showSnack('Could not get a GPS fix — try again outdoors');
    } finally {
      if (mounted) setState(() => _locating = false);
    }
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
        .where((p) => p.latitude.isFinite && p.longitude.isFinite)
        .toList();
    final targets = usable;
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
        padding: const EdgeInsets.fromLTRB(60, 160, 60, 320),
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
    final camera = _mapController.camera;
    _mapController.moveSafe(camera.center, camera.zoom + delta,
        context: 'zoom-button');
  }

  Future<void> _handleMapLongPress(
    TapPosition tapPosition,
    LatLng point,
  ) async {
    _showSnack('Fetching location details…');

    String placeName = "Unknown Location";
    try {
      final url = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse?format=json&lat=${point.latitude}&lon=${point.longitude}&zoom=18&addressdetails=1',
      );
      final response = await http.get(
        url,
        headers: {'User-Agent': 'GoYoApp/1.0'},
      );
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data['display_name'] != null) {
          placeName = data['display_name'].split(',').first;
        }
      }
    } catch (e) {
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
        TextEditingController(text: point.latitude.toStringAsFixed(4));
    final lonCtrl =
        TextEditingController(text: point.longitude.toStringAsFixed(4));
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

    InputDecoration dec(String hint) => InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(fontSize: 13, color: GoYo.textMuted),
          filled: true,
          fillColor: GoYo.bg,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        );

    Widget label(String text) => Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 6),
          child: Text(text,
              style: GoogleFonts.inter(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: GoYo.ink)),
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
            color: GoYo.card,
            borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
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
                      color: GoYo.line,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: GoYo.teal.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(Icons.add_location_alt_rounded,
                          color: GoYo.tealDark, size: 21),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Add a new place',
                            style: GoogleFonts.inter(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: GoYo.ink,
                            ),
                          ),
                          Text(
                            'Reviewed by an admin before going public',
                            style: TextStyle(
                                fontSize: 11.5, color: GoYo.textMuted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                label('Name'),
                TextField(
                  controller: nameCtrl,
                  style: TextStyle(fontSize: 13.5, color: GoYo.ink),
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
                        style: TextStyle(fontSize: 13.5, color: GoYo.ink),
                        decoration: dec('Latitude'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: lonCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true, signed: true),
                        style: TextStyle(fontSize: 13.5, color: GoYo.ink),
                        decoration: dec('Longitude'),
                      ),
                    ),
                  ],
                ),
                label('Category'),
                SizedBox(
                  height: 38,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: _categories.map((c) {
                      final selected = categoryId == c.id;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(c.name),
                          selected: selected,
                          selectedColor: GoYo.navy,
                          backgroundColor: GoYo.bg,
                          labelStyle: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: selected ? Colors.white : GoYo.textMuted,
                          ),
                          onSelected: (_) => setSheet(
                              () => categoryId = selected ? null : c.id),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                label('Entry cost'),
                Row(
                  children: [false, true].map((paid) {
                    final selected = isPaid == paid;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(paid ? 'Paid' : 'Free'),
                        selected: selected,
                        selectedColor:
                            paid ? GoYo.amber : const Color(0xFF16A34A),
                        backgroundColor: GoYo.bg,
                        labelStyle: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: selected ? Colors.white : GoYo.textMuted,
                        ),
                        onSelected: (_) => setSheet(() => isPaid = paid),
                      ),
                    );
                  }).toList(),
                ),
                label('Opening hours (optional)'),
                Row(
                  children: [
                    SizedBox(
                      height: 26,
                      width: 44,
                      child: FittedBox(
                        fit: BoxFit.fill,
                        child: Switch(
                          value: is24Hours,
                          activeThumbColor: GoYo.teal,
                          onChanged: (v) => setSheet(() => is24Hours = v),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text('Open 24 hours',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: GoYo.ink)),
                  ],
                ),
                if (!is24Hours) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          onTap: () async {
                            final picked = await showTimePicker(
                                context: ctx, initialTime: TimeOfDay.now());
                            if (picked != null) {
                              setSheet(() => openTime = fmtTime(picked));
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 13),
                            decoration: BoxDecoration(
                              color: GoYo.bg,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.schedule_rounded,
                                    size: 16, color: GoYo.textMuted),
                                const SizedBox(width: 8),
                                Text(
                                  openTime ?? 'Opens',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: openTime == null
                                        ? GoYo.textMuted
                                        : GoYo.ink,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: GestureDetector(
                          onTap: () async {
                            final picked = await showTimePicker(
                                context: ctx, initialTime: TimeOfDay.now());
                            if (picked != null) {
                              setSheet(() => closeTime = fmtTime(picked));
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 13),
                            decoration: BoxDecoration(
                              color: GoYo.bg,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.schedule_rounded,
                                    size: 16, color: GoYo.textMuted),
                                const SizedBox(width: 8),
                                Text(
                                  closeTime ?? 'Closes',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: closeTime == null
                                        ? GoYo.textMuted
                                        : GoYo.ink,
                                  ),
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
                  style: TextStyle(fontSize: 13.5, color: GoYo.ink),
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
                          if (picked == null) return;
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
                          setSheet(() => uploading = false);
                        },
                  child: Container(
                    height: 90,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: GoYo.bg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: GoYo.line),
                      image: imageUrl != null
                          ? DecorationImage(
                              image: NetworkImage(
                                  '${ApiConfig.baseUrl}$imageUrl'),
                              fit: BoxFit.cover)
                          : null,
                    ),
                    child: uploading
                        ? const Center(
                            child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: GoYo.tealDark)))
                        : (imageUrl == null
                            ? Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.add_a_photo_rounded,
                                        size: 18, color: GoYo.textMuted),
                                    const SizedBox(width: 8),
                                    Text('Add a photo (optional)',
                                        style: TextStyle(
                                            fontSize: 12.5,
                                            color: GoYo.textMuted)),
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
                              borderRadius: BorderRadius.circular(14)),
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
                          backgroundColor: GoYo.teal,
                          foregroundColor: GoYo.navy,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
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
        setState(() => _userRatings[placeId] = rating);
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
    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/users/$_currentUserEmail/progress'),
      );
      if (response.statusCode == 200 && mounted) {
        final data = json.decode(response.body);
        setState(() {
          _userLevel = data['level'] ?? 0;
          _completedPlaceIds
            ..clear()
            ..addAll((data['completed_place_ids'] as List? ?? []).cast<int>());
        });
        // Share the fresh progression app-wide (profile bar, etc.).
        ProgressSync.instance.apply(data);
      }
    } catch (e) {
      debugPrint("Error fetching progress: $e");
    }
  }

  /// Sends raw coordinates to the server, which alone decides whether the
  /// completion is legit (radius + anti-spoofing). Returns the claim payload
  /// on success, or null (with a user-facing snack) on rejection.
  Future<Map<String, dynamic>?> _claimVisit(PlaceModel place) async {
    if (_currentUserEmail.isEmpty) {
      _showSnack('Sign in to complete spots');
      return null;
    }
    Position pos;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _showSnack('Turn on location services to complete spots');
        return null;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _showSnack('Location permission is needed to verify your visit');
        return null;
      }
      pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
    } catch (e) {
      _showSnack('Could not get a GPS fix — try again outdoors');
      return null;
    }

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
      final data = json.decode(response.body);
      if (response.statusCode == 200) {
        setState(() {
          _completedPlaceIds.add(place.id);
          _userLevel = data['level'] ?? _userLevel;
        });
        // The claim response carries the new totals — push them app-wide
        // immediately so the profile XP bar rises without any refetch.
        ProgressSync.instance.apply(data);
        return data;
      }
      final detail = (data['detail'] ?? '') as String;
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
    } catch (e) {
      // No network (hill top, dead zone): store-and-forward. The GPS fix
      // came from satellites; evaluate the cached geofence locally, queue
      // the timestamped claim, and sync automatically when back online.
      final offline = await OfflineVisitQueue.instance.handleOffline(
          place: place, email: _currentUserEmail, pos: pos);
      final status = offline['status'];
      if (status == 'queued_offline') {
        setState(() => _completedPlaceIds.add(place.id));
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

  Future<List<Map<String, dynamic>>> _fetchPlacePhotos(int placeId) async {
    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos'),
      );
      if (response.statusCode == 200) {
        return (json.decode(response.body) as List).cast<Map<String, dynamic>>();
      }
    } catch (e) {
      debugPrint("Error fetching photos: $e");
    }
    return [];
  }

  /// Picks an image and uploads it as a visit photo (server enforces 3/user).
  Future<bool> _uploadVisitPhoto(int placeId) async {
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        imageQuality: 85,
      );
      if (picked == null) return false;
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos'),
      )
        ..fields['user_email'] = _currentUserEmail
        ..files.add(await http.MultipartFile.fromPath('file', picked.path));
      final response = await http.pinnedClient.send(request);
      if (response.statusCode == 200) {
        _showSnack('Photo added!');
        return true;
      }
      final body = json.decode(await response.stream.bytesToString());
      _showSnack(body['detail'] ?? 'Could not upload photo');
    } catch (e) {
      _showSnack('Photo upload failed');
    }
    return false;
  }

  Future<void> _toggleSavePlace(int placeId, bool shouldUnsave) async {
    if (_currentUserEmail.isEmpty) {
      // Guest: keep the saved list on the device.
      if (shouldUnsave) {
        await GuestStore.removeSavedPlace(placeId);
      } else {
        await GuestStore.addSavedPlace(placeId);
      }
      _fetchSavedPlaces();
      SavedSpotsSync.instance.bump(); // update Saved/Itinerary pages instantly
      return;
    }
    try {
      final url =
          '${ApiConfig.baseUrl}/api/app/users/$_currentUserEmail/saved-places/$placeId';
      final response = shouldUnsave
          ? await http.delete(Uri.parse(url))
          : await http.post(Uri.parse(url));
      if (response.statusCode == 200) {
        _fetchSavedPlaces();
        SavedSpotsSync.instance.bump(); // update Saved/Itinerary pages instantly
      }
    } catch (e) {
      debugPrint("Error toggling save place: $e");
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
    return Scaffold(
      body: Stack(
        children: [
          // 1. Map (classic style tiles)
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: const LatLng(54.5, -2.0),
              initialZoom: 6.0,
              minZoom: 4.0,
              maxZoom: 18.0,
              onLongPress: _handleMapLongPress,
              onPositionChanged: (position, hasGesture) {
                if (hasGesture && _sheetController.isAttached) {
                  // Panning the map tucks the sheet down to its peek — never
                  // fully behind the nav bar — so it stays grabbable.
                  if (_sheetController.size > 0.22) {
                    _sheetController.animateTo(
                      0.2,
                      duration: const Duration(milliseconds: 300),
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
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.goyonders.goyo',
                // Disk-cache tiles as they're viewed and serve downloaded
                // areas offline.
                tileProvider: DiskCacheTileProvider(),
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
              MarkerLayer(
                markers: _places.map((place) {
                  final isMatch = _matchesFilters(place);
                  final isSaved = _savedPlaceIds.contains(place.id);
                  final imageUrl =
                      place.imageUrl != null && place.imageUrl!.isNotEmpty
                          ? '${ApiConfig.baseUrl}${place.imageUrl}'
                          : null;
                  return Marker(
                    point: LatLng(place.latitude, place.longitude),
                    width: 46,
                    height: 54,
                    alignment: Alignment.topCenter,
                    child: GestureDetector(
                      onTap: () => _showPlaceSheet(place),
                      onLongPress: () => _showPlaceSheet(place),
                      child: _MapPin(
                        saved: isSaved,
                        dimmed: !isMatch,
                        imageUrl: imageUrl,
                        pending: place.isPending,
                      ),
                    ),
                  );
                }).toList(),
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
                      color: GoYo.teal.withValues(alpha: 0.16),
                      borderColor: GoYo.tealDark.withValues(alpha: 0.45),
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
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                    child: _buildSearchBar(),
                  ),
                  const SizedBox(height: 12),
                  _buildCategoryChips(),
                ],
              ),
            ),
          ),

          // 3. Map action buttons
          Positioned(
            right: 16,
            top: 160,
            child: Column(
              children: [
                _mapButton(
                  _myLocation == null
                      ? Icons.my_location_rounded
                      : Icons.gps_fixed_rounded,
                  'My location  ·  hold to fit all spots',
                  _goToMyLocation,
                  onLongPress: _fitAllSpots,
                  busy: _locating,
                  active: _myLocation != null,
                ),
                const SizedBox(height: 10),
                _mapButton(Icons.add_rounded, 'Zoom in', () => _zoom(1)),
                const SizedBox(height: 10),
                _mapButton(Icons.remove_rounded, 'Zoom out', () => _zoom(-1)),
                const SizedBox(height: 10),
                _mapButton(Icons.download_for_offline_rounded, 'Offline maps',
                    () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const OfflineMapsPage()),
                  );
                  if (mounted) _fetchPlaces();
                }),
              ],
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
            child: DraggableScrollableSheet(
              controller: _sheetController,
              initialChildSize: 0.4,
              // Peek height keeps the drag handle + title above the floating
              // nav bar so the sheet can always be grabbed and pulled back up.
              minChildSize: 0.2,
              maxChildSize: 1.0,
              snap: true,
              snapSizes: const [0.4],
              builder:
                  (BuildContext context, ScrollController scrollController) {
                // In nearby mode the server already filtered to the radius and
                // sorted by rating (distance tiebreak) — keep its order.
                final displayPlaces = _nearbyActive
                    ? _nearbyPlaces.where(_matchesFilters).toList()
                    : (_places.where(_matchesFilters).toList()
                      ..sort((a, b) {
                        final cmp = b.rating.compareTo(a.rating);
                        if (cmp == 0) {
                          return b.numRatings.compareTo(a.numRatings);
                        }
                        return cmp;
                      }));

                return Container(
                  decoration: BoxDecoration(
                    color: GoYo.card,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(26),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: GoYo.navy.withValues(alpha: 0.18),
                        blurRadius: 20,
                        offset: const Offset(0, -6),
                      ),
                    ],
                  ),
                  child: RefreshIndicator(
                    color: GoYo.tealDark,
                    onRefresh: () => _fetchPlaces(force: true),
                    child: ListView(
                      controller: scrollController,
                      physics: const AlwaysScrollableScrollPhysics(),
                      // Bottom inset clears the floating nav bar so the last
                      // places aren't hidden behind it when fully expanded.
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 110),
                      children: [
                        GestureDetector(
                          onTap: () {
                            if (_sheetController.isAttached &&
                                _sheetController.size < 0.4) {
                              _sheetController.animateTo(
                                0.4,
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeOut,
                              );
                            }
                          },
                          behavior: HitTestBehavior.opaque,
                          child: Column(
                            children: [
                              const SizedBox(height: 10),
                              Center(
                                child: Container(
                                  width: 42,
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: GoYo.line,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 16),
                              Row(
                                children: [
                                  Container(
                                    width: 4,
                                    height: 18,
                                    decoration: BoxDecoration(
                                      color: GoYo.teal,
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      _nearbyActive
                                          ? 'In $_nearbyLabel'
                                          : 'Top Places to Visit',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: GoogleFonts.inter(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w800,
                                        color: GoYo.ink,
                                        letterSpacing: -0.3,
                                      ),
                                    ),
                                  ),
                                  if (_nearbyActive) ...[
                                    Container(
                                      margin: const EdgeInsets.only(right: 6),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color:
                                            GoYo.teal.withValues(alpha: 0.15),
                                        borderRadius:
                                            BorderRadius.circular(20),
                                      ),
                                      child: const Text(
                                        'Top rated',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                          color: GoYo.tealDark,
                                        ),
                                      ),
                                    ),
                                  ],
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: GoYo.bg,
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      '${displayPlaces.length} spots',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: GoYo.textMuted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),
                            ],
                          ),
                        ),
                        if (displayPlaces.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 40),
                            child: Column(
                              children: [
                                Icon(Icons.search_off_rounded,
                                    size: 44, color: GoYo.textMuted),
                                const SizedBox(height: 12),
                                Text(
                                  _nearbyActive
                                      ? 'No spots in $_nearbyLabel yet.'
                                      : (_places.isEmpty
                                          ? 'No places on the map yet.'
                                          : 'No places match your search.'),
                                  style:
                                      TextStyle(color: GoYo.textMuted),
                                ),
                              ],
                            ),
                          )
                        else ...[
                          ...displayPlaces
                              .take(_listVisible)
                              .map((place) => _buildPlaceCard(place)),
                          if (displayPlaces.length > _listVisible)
                            GestureDetector(
                              onTap: () => setState(
                                  () => _listVisible += _listPageSize),
                              child: Container(
                                margin: const EdgeInsets.only(top: 6),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                                decoration: BoxDecoration(
                                  color: GoYo.teal.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Center(
                                  child: Text(
                                    'Show more '
                                    '(${displayPlaces.length - _listVisible} left)',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: GoYo.tealDark,
                                    ),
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
            ),
          ),
        ],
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
        builder: (ctx, setSheet) => Container(
          decoration: BoxDecoration(
            color: GoYo.card,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 22),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: GoYo.line,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Filters',
                        style: GoogleFonts.inter(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink,
                        ),
                      ),
                    ),
                    if (_minRating > 0 || _costFilter != 'any')
                      TextButton(
                        onPressed: () {
                          setState(() {
                            _minRating = 0;
                            _costFilter = 'any';
                            _resetListWindow();
                          });
                          setSheet(() {});
                        },
                        child: Text('Clear all',
                            style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: GoYo.tealDark)),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text('MINIMUM RATING',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                        color: GoYo.textMuted)),
                const SizedBox(height: 6),
                for (final opt in ratingOptions)
                  InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      setState(() {
                        _minRating = opt;
                        _resetListWindow();
                      });
                      setSheet(() {});
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 11),
                      margin: const EdgeInsets.only(bottom: 4),
                      decoration: BoxDecoration(
                        color: _minRating == opt
                            ? GoYo.teal.withValues(alpha: 0.14)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          if (opt == 0)
                            Icon(Icons.star_border_rounded,
                                size: 20, color: GoYo.textMuted)
                          else
                            const Icon(Icons.star_rounded,
                                size: 20, color: Colors.amber),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              opt == 0
                                  ? 'Any rating'
                                  : '${opt.toStringAsFixed(opt % 1 == 0 ? 0 : 1)} stars & up',
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: GoYo.ink,
                              ),
                            ),
                          ),
                          if (_minRating == opt)
                            const Icon(Icons.check_circle_rounded,
                                size: 20, color: GoYo.tealDark),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                Text('ENTRY COST',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                        color: GoYo.textMuted)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (final (value, label, icon) in costOptions) ...[
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () {
                            setState(() {
                              _costFilter = value;
                              _resetListWindow();
                            });
                            setSheet(() {});
                          },
                          child: Container(
                            padding:
                                const EdgeInsets.symmetric(vertical: 11),
                            decoration: BoxDecoration(
                              color: _costFilter == value
                                  ? GoYo.teal.withValues(alpha: 0.14)
                                  : GoYo.bg,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: _costFilter == value
                                    ? GoYo.tealDark
                                    : GoYo.line,
                                width: _costFilter == value ? 1.4 : 1,
                              ),
                            ),
                            child: Column(
                              children: [
                                Icon(icon,
                                    size: 19,
                                    color: _costFilter == value
                                        ? GoYo.tealDark
                                        : GoYo.textMuted),
                                const SizedBox(height: 3),
                                Text(
                                  label,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                    color: _costFilter == value
                                        ? GoYo.tealDark
                                        : GoYo.ink,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (value != 'paid') const SizedBox(width: 8),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBar() {
    return Container(
      height: 54,
      decoration: BoxDecoration(
        color: GoYo.card,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: GoYo.navy.withValues(alpha: 0.12),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, color: GoYo.tealDark, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _searchController,
              textInputAction: TextInputAction.search,
              onChanged: (value) {
                setState(() {
                  _searchQuery = value;
                  _resetListWindow();
                  if (_nearbyActive) _clearNearby();
                });
              },
              onSubmitted: _searchNearby,
              decoration: InputDecoration(
                hintText: 'Search places, or a city + enter…',
                border: InputBorder.none,
                isCollapsed: true,
                hintStyle: TextStyle(
                  color: GoYo.textMuted,
                  fontWeight: FontWeight.w500,
                  fontSize: 14.5,
                ),
              ),
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 14.5,
                color: GoYo.ink,
              ),
            ),
          ),
          // Filters (rating + entry cost): tinted when active, shows the
          // chosen minimum and/or Free/Paid.
          Builder(builder: (context) {
            final filterActive = _minRating > 0 || _costFilter != 'any';
            final labelParts = <String>[
              if (_minRating > 0)
                '${_minRating.toStringAsFixed(_minRating % 1 == 0 ? 0 : 1)}★+',
              if (_costFilter == 'free') 'Free',
              if (_costFilter == 'paid') 'Paid',
            ];
            return GestureDetector(
              onTap: _showRatingFilterSheet,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: filterActive
                      ? GoYo.teal.withValues(alpha: 0.16)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.tune_rounded,
                        size: 20,
                        color:
                            filterActive ? GoYo.tealDark : GoYo.textMuted),
                    if (labelParts.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      Text(
                        labelParts.join(' · '),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: GoYo.tealDark,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }),
          const SizedBox(width: 6),
          if (_nearbyLoading)
            const SizedBox(
              width: 18,
              height: 18,
              child:
                  CircularProgressIndicator(strokeWidth: 2, color: GoYo.tealDark),
            )
          else if (_searchQuery.isNotEmpty || _nearbyActive)
            GestureDetector(
              onTap: () {
                _searchController.clear();
                setState(() => _searchQuery = '');
                _clearNearby();
              },
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: GoYo.bg,
                  shape: BoxShape.circle,
                ),
                child:
                    Icon(Icons.close_rounded, size: 16, color: GoYo.ink),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCategoryChips() {
    if (_categories.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: _categories.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final isAll = index == 0;
          final cat = isAll ? null : _categories[index - 1];
          final selected =
              isAll ? _selectedCategory == null : _selectedCategory?.id == cat!.id;
          return Semantics(
            label: isAll ? 'All categories' : 'Filter: ${cat!.name}',
            button: true,
            selected: selected,
            child: GestureDetector(
              // Tapping the active category again clears back to "All".
              onTap: () => setState(() {
                _selectedCategory = (selected || isAll) ? null : cat;
                _resetListWindow();
              }),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 15),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected ? GoYo.navy : GoYo.card,
                  borderRadius: BorderRadius.circular(30),
                  boxShadow: [
                    BoxShadow(
                      color: GoYo.navy.withValues(alpha: 0.1),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: Text(
                  isAll ? 'All' : cat!.name,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: selected ? GoYo.teal : GoYo.ink,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _mapButton(
    IconData icon,
    String tooltip,
    VoidCallback onTap, {
    VoidCallback? onLongPress,
    bool busy = false,
    bool active = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: GestureDetector(
          onTap: busy ? null : onTap,
          onLongPress: onLongPress,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: GoYo.card,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: GoYo.navy.withValues(alpha: 0.14),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: busy
                ? Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.2, color: GoYo.tealDark),
                    ),
                  )
                : Icon(icon,
                    color: active ? GoYo.tealDark : GoYo.ink, size: 21),
          ),
        ),
      ),
    );
  }

  Widget _buildPlaceCard(PlaceModel place) {
    final isSaved = _savedPlaceIds.contains(place.id);
    final distanceMi = _nearbyActive ? _nearbyDistancesMi[place.id] : null;
    return GestureDetector(
      onTap: () => _showPlaceSheet(place),
      child: Container(
        margin: const EdgeInsets.only(bottom: 18),
        child: Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: place.imageUrl != null && place.imageUrl!.isNotEmpty
                  ? Image.network(
                      '${ApiConfig.baseUrl}${place.imageUrl}',
                      height: 190,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        height: 190,
                        color: GoYo.bg,
                        child: Icon(Icons.landscape_rounded,
                            size: 44, color: GoYo.textMuted),
                      ),
                    )
                  : Container(
                      height: 190,
                      width: double.infinity,
                      color: GoYo.bg,
                      child: Icon(Icons.landscape_rounded,
                          size: 44, color: GoYo.textMuted),
                    ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  gradient: LinearGradient(
                    begin: Alignment.center,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      GoYo.navy.withValues(alpha: 0.82),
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
                  if (place.rating > 0)
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 5),
                      decoration: BoxDecoration(
                        color: GoYo.card.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.star_rounded,
                              color: GoYo.amber, size: 15),
                          const SizedBox(width: 3),
                          Text(
                            place.rating.toStringAsFixed(1),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: GoYo.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (distanceMi != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 5),
                      decoration: BoxDecoration(
                        color: GoYo.teal.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.near_me_rounded,
                              color: GoYo.ink, size: 13),
                          const SizedBox(width: 3),
                          Text(
                            '${distanceMi.toStringAsFixed(1)} mi',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: GoYo.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            // Save button (top-right)
            Positioned(
              top: 10,
              right: 10,
              child: GestureDetector(
                onTap: () {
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
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: isSaved
                        ? GoYo.teal
                        : Colors.black.withValues(alpha: 0.35),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    isSaved
                        ? Icons.bookmark_rounded
                        : Icons.bookmark_outline_rounded,
                    color: isSaved ? GoYo.navy : Colors.white,
                    size: 19,
                  ),
                ),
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
                    style: GoogleFonts.inter(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                    ),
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
                            borderRadius: BorderRadius.circular(20),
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
          color: GoYo.tealDark,
          // White collar lifts the puck off busy map tiles.
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: [
            BoxShadow(
              color: GoYo.navy.withValues(alpha: 0.35),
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
        color: GoYo.tealDark,
        child: const Icon(Icons.person_rounded, color: Colors.white, size: 24),
      );
}

/// Modern map pin.
/// Unsaved spots show the place photo inside the pin head (falling back to a
/// navy icon pin when there is no image). Once saved, the pin switches to the
/// teal bookmark style. Dimmed when filtered out by search/category.
class _MapPin extends StatelessWidget {
  final bool saved;
  final bool dimmed;
  final String? imageUrl;

  /// Awaiting admin review — amber pin, visible only to the submitter.
  final bool pending;

  const _MapPin(
      {required this.saved,
      required this.dimmed,
      this.imageUrl,
      this.pending = false});

  @override
  Widget build(BuildContext context) {
    final color = pending ? GoYo.amber : (saved ? GoYo.tealDark : GoYo.navy);

    Widget head;
    if (saved) {
      head = const Icon(
        Icons.bookmark_rounded,
        color: Colors.white,
        size: 18,
      );
    } else if (imageUrl != null) {
      head = ClipOval(
        child: Image.network(
          imageUrl!,
          width: 38,
          height: 38,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => const Icon(
            Icons.place_rounded,
            color: GoYo.teal,
            size: 18,
          ),
        ),
      );
    } else {
      head = const Icon(
        Icons.place_rounded,
        color: GoYo.teal,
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
              BoxShadow(
                color: GoYo.navy.withValues(alpha: 0.35),
                blurRadius: 6,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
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
