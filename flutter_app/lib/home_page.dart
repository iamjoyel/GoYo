import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'dart:async';
import 'dart:convert';
import 'package:carousel_slider/carousel_slider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_config.dart';
import 'services/app_routing.dart';
import 'services/server_time.dart';
import 'app_theme.dart';
import 'widgets/place_image.dart';
import 'widgets/category_illustration.dart';
import 'widgets/home_map_backdrop.dart';
import 'widgets/soft.dart';
import 'coming_soon_page.dart';
import 'support_chat_page.dart';
import 'models/itinerary_state.dart';
import 'models/place_model.dart';
import 'services/api_cache.dart';
import 'services/app_sync.dart';
import 'services/guest_store.dart';
import 'services/load_state.dart';
import 'services/local_itinerary_store.dart';
import 'services/proximity_alert_service.dart';
import 'services/foreground_poller.dart';
import 'services/session_guard.dart';
import 'services/tab_refresh.dart';

/// An admin's answer to a photo this traveller reported. The bell is the only
/// place it can be read, so it is shown whole rather than cut to two lines.
bool isReportReply(Map<String, dynamic> n) {
  final payload = n['payload'];
  return payload is Map && payload['kind'] == 'photo_report_reply';
}

class HomePage extends StatefulWidget {
  final VoidCallback? onExploreTap;

  /// Opens the itinerary overlay (used by the Upcoming Trip card).
  final VoidCallback? onOpenItinerary;

  /// Switch to the Connect tab — where a tapped chat notification leads.
  final VoidCallback? onOpenConnect;

  /// Switch to the Profile tab, for notices about a place someone submitted.
  final VoidCallback? onOpenProfile;

  /// Whether Home is on screen. It lives in the tab stack and is never
  /// disposed, so without this its refresh ran on every other tab (QA A-09).
  final bool active;

  const HomePage({super.key, this.onExploreTap, this.onOpenItinerary,
      this.onOpenConnect, this.onOpenProfile, this.active = true});

  /// What the bell's stamp, swipe and Clear all are sent through. Swappable
  /// for tests; in production the one pinned client, so the Bearer token and
  /// API telemetry still apply. A static field is built on first read, so a
  /// test that swaps it first never builds the real one.
  @visibleForTesting
  static http.Client bellClient = http.pinnedClient;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool isLoading = true;
  bool hasError = false;

  /// Why the feed failed, when [hasError]. It was one card for everything --
  /// "We couldn't reach GoYo, check your connection" -- so two testers whose
  /// connections worked spent a week on it while the server refused their
  /// 30-day-old session, and "Try again" re-sent the same dead token.
  LoadFailure? _failure;

  /// A session SessionGuard let go, with nobody signed in since: Home says
  /// so above the guest feed, with the way back in.
  bool _sessionEnded = false;
  List<dynamic> highlights = [];
  List<dynamic> destinations = [];
  Map<String, dynamic> config = {};
  // Where the Top Destinations came from: manual list or auto (top-rated
  // spots in the user's country) — auto items carry a tappable place_id.
  Map<String, dynamic> destMeta = {};

  /// The feed body on screen, so a poll that brings back the same bytes
  /// changes nothing (see [_applyHome]).
  String? _homeBody;

  /// The highlights carousel as last built, and the palette it was built
  /// under (see [_highlightsCarousel]).
  _HighlightsCarousel? _carousel;
  bool? _carouselDark;

  /// Whether this run of the app has dropped the feed's old per-location
  /// cache entries (see [fetchData]).
  static bool _legacyHomeKeysDropped = false;
  // The next itinerary that hasn't finished yet (soonest start date).
  Map<String, dynamic>? _upcomingTrip;

  /// The upcoming trip's photo (its best-rated stop), and which trip it was
  /// found for, so the 30-second refresh does not look it up again.
  String? _upcomingTripImage;
  Object? _tripImageFor;
  /// Refreshes Home every 30 s while it is on screen and the app is in front,
  /// and at once on coming back after longer than that.
  late final ForegroundPoller _refresh;

  // Notification centre: connections, new messages, app updates.
  String? _userEmail;
  List<Map<String, dynamic>> _notifications = [];
  Map<String, dynamic>? _appUpdate;

  /// Numbers each notifications request as it is sent. A reply that lands
  /// after a newer one, or after a change made here (viewing, a swipe, Clear
  /// all), is the server's answer from before it: applied, it put a cleared
  /// badge or a swiped row back until the next poll.
  int _bellSeq = 0;

  /// Replies numbered at or below this were sent before a change made here;
  /// see [_bellChanged].
  int _bellFloor = 0;

  /// The number of the reply on screen.
  int _bellShown = 0;

  /// Changes made here whose request is still out. The floor alone let
  /// through a poll sent after the change but answered before the server
  /// had it, which put the badge back; while any is out, no reply lands.
  int _bellPending = 0;

  /// The badge counts what has NOT been looked at yet.
  ///
  /// The list itself keeps showing items for an hour after viewing, so
  /// counting its length would leave a red dot on the bell long after the
  /// person dealt with everything in it.
  int get _notifCount =>
      _notifications.where((n) => n['seen'] != true).length +
          (_appUpdate != null ? 1 : 0);

  @override
  void initState() {
    super.initState();
    _refresh = ForegroundPoller(
      period: const Duration(seconds: 30),
      active: widget.active,
      onTick: () {
        if (!mounted) return;
        fetchData();
        // The bell used to be refreshed only once, in initState, because
        // Connect's WebSocket was open from launch and pushed anything new.
        // Connect is no longer built until it is opened, so without this a
        // message that arrives while you sit on Home is never noticed.
        _fetchNotifications();
      },
    );
    fetchData();
    _fetchNotifications(peek: true);
    TabRefresh.request.addListener(_onTabRefresh);
  }

  /// Home's pull-to-refresh, so a hold on the tab can show the same spinner.
  final _pullKey = GlobalKey<RefreshIndicatorState>();

  /// A hold on Home's nav-bar tab (TabRefresh): exactly what a pull does,
  /// spinner and all. The failure card has no pull to show, so it reloads as
  /// its Try again button does, asking what a pull asks; the first load is
  /// already on its way.
  void _onTabRefresh() {
    if (!mounted || !TabRefresh.isFor(TabRefresh.home)) return;
    final pull = _pullKey.currentState;
    if (pull != null) {
      pull.show();
      return;
    }
    if (isLoading) return;
    setState(() => isLoading = true);
    fetchData(force: true);
    _fetchNotifications(force: true);
  }

  @override
  void didUpdateWidget(HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _refresh.active = widget.active;
    // Back on screen, most often from the itinerary overlay, where a trip may
    // just have been saved or deleted. The poll no longer runs behind the
    // overlay, and the upcoming-trip card is local and cheap to re-read.
    if (widget.active && !oldWidget.active) _loadUpcomingTrip();
  }

  /// Home's locate button: open Explore on the traveller's own position.
  void _openMyLocation() {
    ExploreFocus.instance.locateMe();
    widget.onExploreTap?.call();
  }

  /// The bell's two lists, side by side and each on its own: one after the
  /// other, a failed or slow notifications request held back or skipped the
  /// app-update check. Both are kept on disk, because uncached a cold start
  /// offline showed an empty bell over notifications the phone had seen.
  /// [force] for the sheet and pull-to-refresh, which must show the latest.
  /// [peek] for Home's first fetch: the copies on disk paint before the
  /// network answers, as the feed's does in [fetchData]. Without it an
  /// unseen list the phone held showed no badge until then.
  Future<void> _fetchNotifications(
      {bool force = false, bool peek = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _userEmail = prefs.getString('user_email');
      final email = _userEmail ?? '';
      if (email.isEmpty && _notifications.isNotEmpty && mounted) {
        setState(() => _notifications = []);
      }

      await Future.wait([
        if (email.isNotEmpty)
          _bellList(
            _notificationsUri(email),
            'notifications',
            // Zero, so every poll asks the server. Under a TTL a poll inside
            // it answered from the cache, and the half-TTL refresh behind it
            // was never painted. The cache keeps the offline copy and one
            // request shared between callers.
            ttl: Duration.zero,
            cacheKey: 'notifs:$email',
            force: force,
            peek: peek,
            ordered: true,
            apply: (list) => _notifications =
                list.map((e) => Map<String, dynamic>.from(e)).toList(),
          ),
        _bellList(
          Uri.parse('${ApiConfig.baseUrl}/api/app/app-updates'),
          'updates',
          // Changes with a release, not a conversation.
          ttl: const Duration(minutes: 10),
          cacheKey: 'app-updates',
          force: force,
          peek: peek,
          // App update notice — shown once per device.
          apply: (list) {
            final u =
                list.isEmpty ? null : Map<String, dynamic>.from(list.first);
            final dismissed = prefs.getString('dismissed_update_id');
            _appUpdate = u != null && dismissed != u['id'] ? u : null;
          },
        ),
      ]);
    } catch (e) {
      debugPrint('Error fetching notifications: $e');
    }
  }

  /// The bell's list for [email]. One place, so the fetch and the sheet's
  /// failure check cannot name two different requests.
  Uri _notificationsUri(String email) =>
      Uri.parse('${ApiConfig.baseUrl}/api/connect/notifications/'
          '${Uri.encodeComponent(email)}?unseen_only=true');

  /// Hands [field] of a cached GET to [apply], inside setState, the moment it
  /// lands: waiting for both lists held a ready app update behind a slow
  /// notifications request. Nothing cached and no network applies nothing:
  /// what is on screen stays, and with nothing on screen the sheet says it
  /// could not check rather than "You're all caught up!" (see
  /// [_showNotificationsSheet]). Never throws, so one list failing cannot
  /// cost the bell the other.
  ///
  /// [ordered] numbers the request (see [_bellSeq]): its reply is applied
  /// only if no change made here is still on its way, and it was sent after
  /// the last one and after the reply on screen.
  Future<void> _bellList(Uri uri, String field,
      {required Duration ttl,
      required String cacheKey,
      required bool force,
      required bool peek,
      bool ordered = false,
      required void Function(List list) apply}) async {
    final seq = ordered ? ++_bellSeq : 0;
    bool current() =>
        mounted &&
        (!ordered ||
            (_bellPending == 0 && seq > _bellFloor && seq > _bellShown));
    void paint(String body) {
      final list = json.decode(body)[field] as List;
      setState(() => apply(list));
    }

    if (peek) {
      try {
        final last = await ApiCache.instance.peek(cacheKey);
        // Not recorded as shown: the reply to this same request follows.
        if (last != null && current()) paint(last);
      } catch (e) {
        // An unreadable copy must not stop the fetch below.
        debugPrint('Unreadable cached $field: $e');
      }
    }
    try {
      final body = await ApiCache.instance.get(uri,
          ttl: ttl, persist: true, force: force, cacheKey: cacheKey);
      if (body == null || !current()) return;
      paint(body);
      if (ordered) _bellShown = seq;
    } catch (e) {
      debugPrint('Error fetching $field: $e');
    }
  }

  /// Called when the list is changed here (viewing, a swipe, Clear all) and
  /// again when that change's request returns, with [_bellPending] counting
  /// the time between. Every notifications reply sent before then may be the
  /// server's answer from before the change, so none of them may land; and
  /// the cached copy goes too, or the offline fallback would serve the list
  /// from before it.
  void _bellChanged() {
    _bellFloor = _bellSeq;
    unawaited(ApiCache.instance.invalidate('notifs:').catchError((Object _) {}));
  }

  /// Viewing marks: the server stamps the notifications seen and keeps them
  /// for an hour (pinned team notices until cleared); the app-update notice is
  /// remembered as dismissed on this device.
  Future<void> _markNotificationsViewed() async {
    final update = _appUpdate;
    // Marked here first, not after the stamp: that request has a 30 s
    // timeout, and the badge waited on it. Safe only because no reply lands
    // while the stamp is out, nor one sent before it is back ([_bellChanged]).
    if (mounted) {
      setState(() {
        // Not cleared: viewing no longer deletes anything. The next fetch has
        // the server's word on what is still within its hour and what is
        // pinned.
        for (final n in _notifications) {
          n['seen'] = true;
        }
        _appUpdate = null;
      });
    }
    _bellChanged();
    _bellPending++;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (update != null) {
        await prefs.setString('dismissed_update_id', update['id']);
      }
      if (_userEmail != null && _userEmail!.isNotEmpty) {
        await HomePage.bellClient
            .post(Uri.parse(
                '${ApiConfig.baseUrl}/api/connect/notifications/${Uri.encodeComponent(_userEmail!)}/seen'))
            .timeout(http.kRequestTimeout);
      }
    } catch (_) {
    } finally {
      _bellPending--;
      _bellChanged();
    }
  }

  /// Best-effort live location for the automatic Top Destinations mode.
  /// Never prompts from the home page — only uses a permission the user
  /// already granted elsewhere (Explore/Connect ask properly).
  Future<Position?> _quietPosition() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      final permission = await Geolocator.checkPermission();
      if (permission != LocationPermission.always &&
          permission != LocationPermission.whileInUse) {
        return null;
      }
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) return last;
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.low,
          timeLimit: Duration(seconds: 5),
        ),
      );
    } catch (_) {
      return null;
    }
  }

  void _applyHome(String body) {
    if (!mounted) return;
    // Most 30-second polls bring back the same bytes, so this removes one of
    // the poll's rebuilds of Home. Not all of them: the bell and the trip
    // card still set state each poll, which is why the carousel's
    // PageController leak is stopped in [_highlightsCarousel] instead.
    if (body == _homeBody && !isLoading && !hasError) return;
    final data = json.decode(body);
    setState(() {
      highlights = data['highlights'] ?? [];
      destinations = data['destinations'] ?? [];
      destMeta = Map<String, dynamic>.from(data['dest_meta'] ?? {});
      config = data['config'] ?? {};
      isLoading = false;
      hasError = false;
      _homeBody = body;
    });
  }

  /// [force] for pull-to-refresh: inside the feed's 2-min TTL an unforced
  /// get answers from the cache, so pulling fetched nothing.
  Future<void> fetchData({bool force = false}) async {
    // Beside the feed, not after it: the trip card needs nothing from the
    // feed, and waiting for it held the card behind a location fix and a
    // round trip. It catches its own errors.
    unawaited(_loadUpcomingTrip());
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email') ?? '';
      final ended = email.isEmpty &&
          prefs.getString(SessionGuard.endedEmailKey) != null;
      if (ended != _sessionEnded && mounted) {
        setState(() => _sessionEnded = ended);
      }
      // The feed URL needs a location fix, up to 5 s, before it exists, so
      // the copy cached under it could not even be read until then. Paint the
      // last copy first; the fetch below replaces it. Only while nothing is
      // on screen: a poll would just repaint what is already there.
      if (isLoading) {
        final last = await ApiCache.instance.peek('home:$email');
        if (last != null) {
          try {
            _applyHome(last);
          } catch (e) {
            // An unreadable copy must not stop the fetch below.
            debugPrint('Unreadable cached home feed: $e');
          }
        }
      }
      // The feed used to be cached under its URL, which carries lat/lon:
      // every ~1 km cell visited left a permanent prefs entry, and
      // SharedPreferences is loaded whole before the first frame. Dropped
      // once per run; best effort, the next launch tries again.
      if (!_legacyHomeKeysDropped) {
        _legacyHomeKeysDropped = true;
        unawaited(ApiCache.instance
            .invalidate('/api/app/home')
            .catchError((Object _) {}));
      }
      final pos = await _quietPosition();

      final params = <String, String>{
        // ~1 km precision is plenty for country-level top destinations.
        if (pos != null) 'lat': pos.latitude.toStringAsFixed(2),
        if (pos != null) 'lon': pos.longitude.toStringAsFixed(2),
        if (email.isNotEmpty) 'email': email,
      };
      final query = params.isEmpty
          ? ''
          : '?${params.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&')}';

      // Under the account, not the URL: keyed by its lat/lon, a move of
      // ~1 km missed the cache, and offline that meant the full-page error
      // over a feed the phone still held. Within the 2-min TTL this answers
      // from the last copy (refreshing it in the background after the first
      // minute); past it, it fetches and falls back to that copy offline.
      // On a cold start the peek above has usually painted it already (not on
      // a first launch, nor past the peek's 14-day maxAge).
      final uri = Uri.parse('${ApiConfig.baseUrl}/api/app/home$query');
      final body = await ApiCache.instance.get(
        uri,
        ttl: const Duration(minutes: 2),
        persist: true,
        force: force,
        onRefresh: _applyHome,
        cacheKey: 'home:$email',
      );
      if (!mounted) return;
      if (body != null) {
        try {
          _applyHome(body);
        } on Object catch (e) {
          if (e is! FormatException && e is! TypeError) rethrow;
          // A saved copy that will not read. Inside its TTL the cache serves
          // it without asking, so Home sat on a failure card over a working
          // server until the copy aged out. Drop it and ask once; a second
          // bad answer is the server's, and lands in the catch below.
          await ApiCache.instance.invalidate('home:$email');
          final fresh = await ApiCache.instance.get(uri,
              ttl: const Duration(minutes: 2),
              persist: true,
              force: true,
              cacheKey: 'home:$email');
          if (!mounted) return;
          if (fresh == null) rethrow;
          _applyHome(fresh);
        }
      } else {
        setState(() {
          isLoading = false;
          hasError = highlights.isEmpty && destinations.isEmpty;
          _failure = ApiCache.instance
              .failureFor(uri, cacheKey: 'home:$email');
        });
      }
    } catch (e) {
      debugPrint('Error fetching home data: $e');
      if (!mounted) return;
      setState(() {
        isLoading = false;
        hasError = highlights.isEmpty && destinations.isEmpty;
        _failure = LoadFailure.server;
      });
    }
  }

  // ── Upcoming Trip (the itinerary coming next) ─────────────────────────

  /// Finds the next itinerary that hasn't ended yet across every source:
  /// device-local saves, guest history, and (when signed in) server history.
  Future<void> _loadUpcomingTrip() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email');

      // Tagged: their negative ids look exactly like guest History ones, and
      // opening the trip has to know which store to keep its ticks in.
      final records = <Map<String, dynamic>>[
        for (final rec in await LocalItineraryStore.list())
          {...rec, 'device_save': true},
      ];
      if (email == null || email.isEmpty) {
        records.addAll(await GuestStore.history());
      } else {
        try {
          // Same cached entry the history sheet uses — one download serves
          // both the upcoming-trip card and the sheet. Only while both encode
          // the email: the sheet's raw `@` against this `%40` was two keys.
          final cached = await ApiCache.instance.get(
            Uri.parse(
                '${ApiConfig.baseUrl}/api/app/users/${Uri.encodeComponent(email)}/itineraries'),
            ttl: const Duration(minutes: 5),
            persist: true,
          );
          if (cached != null) {
            records.addAll((jsonDecode(cached)['itineraries'] as List? ?? [])
                .map((e) => Map<String, dynamic>.from(e)));
          }
        } catch (_) {} // offline: local + guest records still work
      }

      final today = DateTime.now();
      final todayDate = DateTime(today.year, today.month, today.day);
      Map<String, dynamic>? best;
      DateTime? bestStart;
      for (final rec in records) {
        final payload = rec['payload'];
        if (payload is! Map) continue;
        // v1 records store start_datetime/end_datetime, v2 start_date/end_date.
        // Reading only v1's keys meant every trip built since the engine
        // rebuild was skipped here, so this card silently stopped appearing.
        final trip = Map<String, dynamic>.from(payload);
        final start = tripDateFromPayload(trip, 'start_datetime', 'start_date');
        if (start == null) continue;
        final end =
            tripDateFromPayload(trip, 'end_datetime', 'end_date') ?? start;
        // Still relevant: the trip hasn't ended yet.
        final endDate = DateTime(end.year, end.month, end.day);
        if (endDate.isBefore(todayDate)) continue;
        if (bestStart == null || start.isBefore(bestStart)) {
          bestStart = start;
          best = rec;
        }
      }
      if (mounted) setState(() => _upcomingTrip = best);
      final key = best == null ? null : (best['id'] ?? best['name'] ?? bestStart);
      if (best != null && key != _tripImageFor) {
        _tripImageFor = key;
        _loadTripImage(best);
      }
    } catch (e) {
      debugPrint('Error loading upcoming trip: $e');
    }
  }

  /// Finds the photo for the upcoming trip card: the best-rated stop in the
  /// plan that has one. A v2 plan's stops carry only ids, so their photos
  /// come from the spot list — the same cached copy Explore reads, under the
  /// same key ([ApiConfig.placesUri]), so this is usually free.
  Future<void> _loadTripImage(Map<String, dynamic> rec) async {
    final plan = rec['plan'];
    final days = plan is Map && plan['days'] is List
        ? plan['days'] as List
        : const <dynamic>[];
    var image = topSpotImage(days, const {});
    try {
      final prefs = await SharedPreferences.getInstance();
      final body = await ApiCache.instance.get(
        ApiConfig.placesUri(prefs.getString('user_email')),
        ttl: const Duration(minutes: 2),
        persist: true,
      );
      if (body != null) {
        final places = <int, PlaceModel>{
          for (final json in (jsonDecode(body) as List))
            if (json is Map)
              (json['id'] as int? ?? 0):
                  PlaceModel.fromJson(Map<String, dynamic>.from(json)),
        };
        image = topSpotImage(days, places) ?? image;
      }
    } catch (_) {} // offline: a v1 leg's own photo, or the fallback
    if (mounted) setState(() => _upcomingTripImage = image);
  }

  /// Loads the upcoming itinerary into the shared planner state and opens
  /// the itinerary view — same restore path as the planner's History sheet.
  Future<void> _openUpcomingTrip() async {
    final rec = _upcomingTrip;
    if (rec == null) return;
    final g = ItineraryGlobalState.instance;
    g.builtPlan =
        ItineraryPlan.fromJson(Map<String, dynamic>.from(rec['plan'] ?? {}));
    g.lastPayload = rec['payload'] != null
        ? Map<String, dynamic>.from(rec['payload'])
        : null;
    g.selectedDayIndex = 0;
    g.hasUnsavedReorder = false;
    // Which record this is: the Save button's device copy, or History
    // (server ids positive, guest ones negative). Every negative id used to
    // be read as a device save, so a guest trip's ticks went nowhere.
    final id = rec['id'] is int ? rec['id'] as int : null;
    final onDevice = rec['device_save'] == true;
    final ticksLoaded = g.beginTrip(
      historyId: onDevice ? null : id,
      localSaveId: onDevice ? id : null,
      sharedRef: rec['shared_ref'] as String?,
      completedDays: (rec['completed_days'] as List? ?? []).cast<int>(),
    );
    // The trip's own answers -- area, dates, daily window -- so "Edit trip"
    // shows what it was built from instead of an empty questionnaire.
    if (rec['shared_ref'] != null) forgetTripAnswers();
    restoreTripAnswers(g.lastPayload);
    ProximityAlertService.instance.syncWithPlan();
    // Its stop ticks come from prefs: open once they are in, so the timeline
    // does not draw the trip unticked first.
    await ticksLoaded;
    if (!mounted) return;
    widget.onOpenItinerary?.call();
  }

  /// Jump to the Explore tab and open the given spot (map + detail sheet).
  void _openSpotOnExplore(int placeId) {
    ExploreFocus.instance.openPlace(placeId);
    widget.onExploreTap?.call();
  }

  /// The stored path, or a stock photo when the content has no image.
  ///
  /// Deliberately returns the path UNRESOLVED: [PlaceImage] turns a relative
  /// `/uploads/...` into the right CDN variant, and passes an absolute URL
  /// (the stock fallback below) straight through.
  String _resolveImage(String? url, {String fallbackSeed = 'travel'}) =>
      (url == null || url.trim().isEmpty)
          ? 'https://picsum.photos/seed/$fallbackSeed/1200/800'
          : url;

  /// The highlights carousel, as the same instance while its inputs are
  /// unchanged.
  ///
  /// carousel_slider 5.1.2 makes a new PageController in every
  /// didUpdateWidget and never disposes the old one, and Home rebuilds on
  /// every 30-second poll (the bell and the trip card set state each time),
  /// so each poll leaked one. Flutter does not update a child whose widget is
  /// identical to the last, so the package never hears of those rebuilds.
  /// What the carousel reads through its own context (width, reduced motion)
  /// still rebuilds it.
  ///
  /// The palette is not read through context: it is static getters. The soft
  /// widgets inside each card depend on the theme and restyle themselves,
  /// but anything else this builds would keep the old palette after a
  /// light/dark flip if the instance were reused, so [GoYo.dark] is part of
  /// the key; every flip rebuilds Home once (MainScreen gets a new `dark`),
  /// which is when this notices. A theme dependency here was the wrong tool:
  /// MaterialApp fades to a new theme over 200 ms, and that rebuilt the
  /// carousel on every frame of the fade, a new PageController each and any
  /// autoplay slide cut off.
  Widget _highlightsCarousel() {
    final last = _carousel;
    // [highlights] is replaced only when a different feed is applied, and
    // the callbacks read [widget] when called, so they never go stale.
    if (last != null &&
        identical(last.highlights, highlights) &&
        last.active == widget.active &&
        _carouselDark == GoYo.dark) {
      return last;
    }
    _carouselDark = GoYo.dark;
    return _carousel = _HighlightsCarousel(
      highlights: highlights,
      active: widget.active,
      resolveImage: _resolveImage,
      onTap: (hl) {
        final placeId = hl['place_id'];
        if (placeId is int) {
          _openSpotOnExplore(placeId);
        } else {
          widget.onExploreTap?.call();
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // Home's column: 20 dp in from a phone's edges, centred at 840 dp on
    // anything wider. Padding rather than a box, so the shelves below still
    // scroll out to the screen's edges.
    final gutter = GoYoLayout.sideGutterOf(context);
    if (isLoading) {
      // The page's own shape, recessed, rather than a spinner in an empty
      // screen: the traveller sees where things will land, and nothing jumps
      // when they do. Static on purpose (see widgets/soft.dart, rule 4).
      return Container(
        color: GoYo.ground,
        child: SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                gutter, GoYoSpace.lg, gutter, 0),
            child: Semantics(
              label: 'Loading',
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: SoftSkeleton(width: 44, height: 44, radius: 22),
                  ),
                  SizedBox(height: GoYoSpace.lg),
                  SoftSkeleton(height: 52, radius: GoYoRadius.pill),
                  SizedBox(height: GoYoSpace.xl),
                  SoftSkeleton(height: 180, radius: GoYoRadius.card),
                  SizedBox(height: GoYoSpace.xl),
                  Row(children: [
                    SoftSkeleton(width: 96, height: 40, radius: GoYoRadius.pill),
                    SizedBox(width: GoYoSpace.sm),
                    SoftSkeleton(width: 128, height: 40, radius: GoYoRadius.pill),
                    SizedBox(width: GoYoSpace.sm),
                    SoftSkeleton(width: 88, height: 40, radius: GoYoRadius.pill),
                  ]),
                  SizedBox(height: GoYoSpace.section),
                  SoftSkeleton(width: 160, height: 24),
                  SizedBox(height: GoYoSpace.lg),
                  SoftSkeleton(height: 200, radius: GoYoRadius.card),
                  SizedBox(height: GoYoSpace.section),
                  SoftSkeleton(height: 156, radius: GoYoRadius.card),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (hasError) {
      // Three problems, three ways out. Only offline is the connection; the
      // server is told apart so nobody resets a working phone over it; and a
      // refused session is let go (softly, see SessionGuard) for a sign-in,
      // since trying again would only send the same dead token.
      final failure = _failure ?? LoadFailure.server;
      final signIn = failure == LoadFailure.unauthorized;
      final (icon, title, message) = switch (failure) {
        LoadFailure.offline => (
            Icons.wifi_off_rounded,
            "You're offline",
            'Connect to the internet and try again.',
          ),
        LoadFailure.server => (
            Icons.cloud_off_rounded,
            "GoYo isn't answering right now",
            'Try again in a moment.',
          ),
        LoadFailure.unauthorized => (
            Icons.lock_outline_rounded,
            'Please sign in again',
            'Your session has ended. Sign in to pick up where you left off.',
          ),
      };
      return Container(
        color: GoYo.ground,
        child: SafeArea(
          child: Center(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: SoftNotice.error(
                icon: icon,
                title: title,
                message: message,
                action: SoftButton.primary(
                  label: signIn ? 'Sign in' : 'Try again',
                  icon: signIn ? Icons.login_rounded : Icons.refresh_rounded,
                  compact: true,
                  onPressed: signIn
                      ? () => SessionGuard.instance.endNow(trigger: 'home')
                      : () {
                          setState(() => isLoading = true);
                          fetchData();
                        },
                ),
              ),
            ),
          ),
        ),
      );
    }

    final heroTitle = (config['hero_title'] ?? 'Discover Your Next Adventure').toString();
    final heroSubtitle = (config['hero_subtitle'] ?? '').toString();
    final heroImage = (config['hero_image'] ?? '').toString();
    final categories =
        (config['categories'] as List?)?.map((c) => c.toString()).toList() ?? const <String>[];

    return Container(
      color: GoYo.ground,
      // Not top: the header's map runs up behind the status bar.
      child: SafeArea(
        top: false,
        child: RefreshIndicator(
          key: _pullKey,
          color: GoYo.accent,
          // The spinner stays until both are back. The bell is here because a
          // pull is how someone asks Home for everything new, and the bell was
          // the one part it never asked.
          onRefresh: () => Future.wait([
            fetchData(force: true),
            _fetchNotifications(force: true),
          ]),
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 110),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildTop(context),
                const SizedBox(height: GoYoSpace.xl),
                if (_sessionEnded) ...[
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: SoftNotice.info(
                      icon: Icons.lock_outline_rounded,
                      message: 'Your session ended. Sign in again to pick up '
                          'where you left off.',
                      action: SoftButton.secondary(
                        label: 'Sign in',
                        icon: Icons.login_rounded,
                        compact: true,
                        onPressed: widget.onOpenProfile,
                      ),
                    ),
                  ),
                  const SizedBox(height: GoYoSpace.lg),
                ],
                if (heroImage.isNotEmpty) ...[
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: HomeHeroBanner(
                      title: heroTitle,
                      subtitle: heroSubtitle,
                      imageUrl: _resolveImage(heroImage, fallbackSeed: 'hero'),
                      onExplore: widget.onExploreTap,
                    ),
                  ),
                  // The chip row below carries its own shadow room.
                  const SizedBox(height: GoYoSpace.sm),
                ],
                if (categories.isNotEmpty) ...[
                  _CategoryChips(
                    categories: categories,
                    onTap: (name) {
                      ExploreFocus.instance.openCategory(name);
                      widget.onExploreTap?.call();
                    },
                  ),
                  const SizedBox(height: GoYoSpace.lg),
                ],
                _sectionHeader(
                  'Highlights',
                  icon: Icons.auto_awesome_rounded,
                ),
                _highlightsCarousel(),
                const SizedBox(height: GoYoSpace.section),
                _sectionHeader(
                  'Upcoming Trips',
                  icon: Icons.calendar_month_rounded,
                  onSeeAll: widget.onOpenItinerary,
                ),
                const SizedBox(height: GoYoSpace.md),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: gutter),
                  child: _upcomingTrip != null
                      ? _UpcomingTripCard(
                          record: _upcomingTrip!,
                          imageUrl: _resolveImage(
                            _upcomingTripImage ?? heroImage,
                            fallbackSeed: 'trip',
                          ),
                          onView: _openUpcomingTrip,
                        )
                      : _PlanTripCard(onPlan: widget.onOpenItinerary),
                ),
                if (topDestinationsTitle(destinations, destMeta)
                    case final destinationsTitle?) ...[
                  const SizedBox(height: GoYoSpace.section),
                  _sectionHeader(
                    destinationsTitle,
                    icon: Icons.place_rounded,
                    onSeeAll: widget.onExploreTap,
                  ),
                  // The card row carries its own shadow room.
                  const SizedBox(height: GoYoSpace.xs),
                  _DestinationsRow(
                    destinations: destinations,
                    resolveImage: _resolveImage,
                    onOpenSpot: _openSpotOnExplore,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The top of Home, on its soft map: the wordmark with the bell, the
  /// strapline, and search with a locate button.
  Widget _buildTop(BuildContext context) {
    // The map stays full-bleed; the words and search sit in Home's column.
    final gutter = GoYoLayout.sideGutterOf(context);
    return Stack(
      children: [
        const Positioned.fill(child: HomeMapBackdrop()),
        Padding(
          padding: EdgeInsets.fromLTRB(
            gutter,
            MediaQuery.paddingOf(context).top + GoYoSpace.lg,
            gutter,
            GoYoSpace.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(),
              const SizedBox(height: GoYoSpace.lg),
              Text(
                'New places. New stories. Same you.',
                style: GoYoType.body.copyWith(color: GoYo.textMuted),
              ),
              const SizedBox(height: GoYoSpace.xl),
              Row(
                children: [
                  Expanded(child: _buildSearchBar()),
                  const SizedBox(width: GoYoSpace.md),
                  SoftIconButton(
                    icon: Icons.my_location_rounded,
                    tooltip: 'Show my location on the map',
                    floating: true,
                    circle: true,
                    size: 52,
                    onPressed: _openMyLocation,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildHeader() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            // The wordmark is a transparent mask, tinted to the brand teal.
            child: Image.asset(
              'assets/brand/goyo_wordmark.png',
              height: 44,
              color: GoYo.verdigris,
              colorBlendMode: BlendMode.srcIn,
              filterQuality: FilterQuality.medium,
              semanticLabel: 'GoYo',
            ),
          ),
        ),
        // Notification bell: connections, new messages, app updates.
        Stack(
          clipBehavior: Clip.none,
          children: [
            SoftIconButton(
              icon: _notifCount > 0
                  ? Icons.notifications_rounded
                  : Icons.notifications_none_rounded,
              // The count is in the label: the badge alone is a red dot a
              // screen reader cannot see.
              tooltip: _notifCount > 0
                  ? 'Notifications, $_notifCount new'
                  : 'Notifications',
              floating: true,
              circle: true,
              size: 52,
              active: _notifCount > 0,
              onPressed: _showNotificationsSheet,
            ),
            if (_notifCount > 0)
              Positioned(
                top: 5,
                right: 5,
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4.5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: GoYo.danger,
                        borderRadius: BorderRadius.circular(GoYoRadius.chip),
                        // Cut out of the bell, which is made of the page.
                        border: Border.all(color: GoYo.ground, width: 1.5),
                      ),
                      child: Text(
                        _notifCount > 9 ? '9+' : '$_notifCount',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          color: GoYo.onDanger,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  // ── Notification centre ──────────────────────────────────────────────

  (IconData, Color, String, String) _describeNotification(
      Map<String, dynamic> n) {
    final payload = n['payload'] is Map
        ? Map<String, dynamic>.from(n['payload'])
        : <String, dynamic>{};
    switch (n['type']) {
      case 'match':
        final other = payload['other'] is Map
            ? Map<String, dynamic>.from(payload['other'])
            : <String, dynamic>{};
        return (
          Icons.people_rounded,
          GoYo.accent,
          'New connection',
          payload['trip_ref'] is String
              ? 'You and ${other['first_name'] ?? 'a traveller'} are now '
                  'connected. Open the trip they shared.'
              : 'You and ${other['first_name'] ?? 'a traveller'} are now connected — say hi!',
        );
      case 'message':
        if (payload['kind'] == 'trip') {
          return (
            Icons.map_rounded,
            GoYo.accent,
            'Someone shared a trip with you',
            'Open the chat to see it.',
          );
        }
        return (
          Icons.chat_bubble_rounded,
          GoYo.accent,
          'New message',
          payload['text']?.toString() ?? 'You have a new message.',
        );
      case 'intro':
        return (
          Icons.waving_hand_rounded,
          GoYo.brass,
          'Intro message',
          payload['text']?.toString() ?? 'Someone said hi without connecting.',
        );
      case 'admin':
        // These are 'admin' too, so that an app that does not know them shows
        // them at all. The body that came with them is for that app: it says
        // to update.
        switch (payload['kind']) {
          case 'group_message':
            return (
              Icons.forum_rounded,
              GoYo.accent,
              'New group message',
              'You have a new message in a group.',
            );
          case 'group_invite':
            return (
              Icons.group_add_rounded,
              GoYo.accent,
              'Group invitation',
              'You have been invited to a group.',
            );
          case 'connection_request':
            return (
              Icons.person_add_rounded,
              GoYo.accent,
              'New connection request',
              'Someone would like to connect with you.',
            );
        }
        {
          // One admin row is also a conversation with us. The server keeps
          // the type 'admin' on purpose, so a build that knows nothing of
          // support still shows it as a notice, and marks it with `kind`
          // instead (backend/main.py:7838) — that is the discriminator here,
          // never the type.
          //
          // Title and body stay the server's own generic strings for both:
          // the payload of a support row carries no message text at all,
          // because a notification shade is read over somebody's shoulder
          // (backend/main.py:7838 sends a fixed SUPPORT_NOTICE_BODY). So
          // there is nothing to preview, and inventing a preview would
          // defeat the reason there is none.
          final chat = payload['kind']?.toString() == 'support_message';
          return (
            chat ? Icons.chat_bubble_rounded : Icons.campaign_rounded,
            chat ? GoYo.accent : GoYo.brass,
            payload['title']?.toString() ?? 'A note from GoYo',
            payload['body']?.toString() ?? '',
          );
        }
      case 'place_rejected':
        final place = payload['place_name']?.toString() ?? 'Your place';
        final reason = payload['reason']?.toString() ?? 'No reason provided.';
        return (
          Icons.wrong_location_rounded,
          GoYo.danger,
          'Place not approved',
          '"$place" wasn\'t added to the map. Reason: $reason',
        );
      default:
        return (
          Icons.notifications_rounded,
          GoYo.textMuted,
          'Notification',
          '',
        );
    }
  }

  /// Where a notification leads when tapped.
  ///
  /// A notification that announces something and then cannot take you to it
  /// is just an interruption. Team notices are the exception: they are the
  /// message, so there is nowhere else to go. The mapping itself lives in
  /// [AppRouting.openFromNotification], shared with push taps.
  void _openNotification(Map<String, dynamic> n) {
    final payload = n['payload'] is Map
        ? Map<String, dynamic>.from(n['payload'])
        : <String, dynamic>{};
    switch (AppRouting.openFromNotification(
        n['type']?.toString(), payload['match_id'],
        kind: payload['kind'],
        ref: payload['ref'],
        tripRef: payload['trip_ref'])) {
      case NotificationTarget.connect:
        widget.onOpenConnect?.call();
        break;
      case NotificationTarget.profile:
        widget.onOpenProfile?.call();
        break;
      case NotificationTarget.support:
        // The sheet is closed first and this returns, because the
        // maybePop() below takes whatever is on top: run after the push it
        // would close the chat it had just opened.
        Navigator.of(context).maybePop();
        _openSupportChat();
        return;
      case NotificationTarget.sharedTrip:
        // Closed first, as for support.
        Navigator.of(context).maybePop();
        AppRouting.openTab.value = NotificationTarget.sharedTrip;
        return;
      case NotificationTarget.stay:
      // Never a notification's:
      case NotificationTarget.explore:
      case NotificationTarget.tripLink:
      case NotificationTarget.planner:
        return;   // team notices stay put
    }
    Navigator.of(context).maybePop();
  }

  /// Open the conversation a tapped support notice belongs to.
  ///
  /// The ref is read from [AppRouting.openSupportRef] and not from the
  /// payload this page still holds, even though the payload is where it came
  /// from. [AppRouting.openFromNotification] is the single place that decides
  /// whether a ref is usable at all — a missing, empty or non-string one is
  /// refused there and never published (services/app_routing.dart) — so
  /// reading the payload again here would be a second idea of the same thing,
  /// free to drift from it. The notifier is the source of truth; the payload
  /// is only how it reached it.
  ///
  /// It is consumed as it is read, which is what the consume-once rule is
  /// for: left set, the next rebuild of anything listening — a rotation, a
  /// theme change, coming back from another tab — would push this chat again
  /// over a traveller who has already arrived.
  ///
  /// The push goes on the root navigator, where the push-tap path puts the
  /// same page: the conversation with us is not part of Connect, and opening
  /// it inside that tab would take it through Connect's profile gate and its
  /// lock. Two ways into one screen must not disagree about where it lands.
  void _openSupportChat() {
    final ref = AppRouting.openSupportRef.value;
    AppRouting.consumeSupport();
    // Unreachable while support is only returned for a published ref, and
    // cheap insurance against opening the chat on nothing if that changes.
    if (ref == null || ref.isEmpty) return;
    Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(builder: (_) => SupportChatPage(ref: ref)));
  }

  /// What shows behind a notification as it is swiped away.
  Widget _dismissBackdrop(Alignment align) => Container(
        margin: const EdgeInsets.only(bottom: GoYoSpace.sm),
        padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.lg),
        alignment: align,
        decoration: BoxDecoration(
          color: GoYo.dangerTint,
          borderRadius: BorderRadius.circular(GoYoRadius.control),
        ),
        child: Icon(Icons.delete_sweep_rounded,
            size: GoYoIconSize.regular, color: GoYo.danger),
      );

  /// Remove one notification server-side after it has been swiped away.
  ///
  /// Deliberately quiet: the row has already gone from the list, and an error
  /// message about a notification the person has just dismissed is noise about
  /// something they no longer care about. The next fetch reconciles.
  Future<void> _dismissNotification(Map<String, dynamic> n) async {
    _bellChanged();
    final id = n['id'];
    if (id == null || _userEmail == null || _userEmail!.isEmpty) return;
    // Counted only past the return above, which has nothing to release it.
    _bellPending++;
    try {
      await HomePage.bellClient
          .delete(Uri.parse('${ApiConfig.baseUrl}/api/connect/notifications/'
              '${Uri.encodeComponent(_userEmail!)}/$id'))
          .timeout(http.kRequestTimeout);
    } catch (_) {
    } finally {
      _bellPending--;
      _bellChanged();
    }
  }

  /// Clear the list by hand. The only thing that removes a pinned team notice,
  /// and the reason those can safely outlive the one-hour grace period.
  Future<void> _clearAllNotifications() async {
    // Off the list first, as a swipe is, not after the request: it has a
    // 30 s timeout, and [_bellChanged] keeps older replies from refilling it.
    final update = _appUpdate;
    if (mounted) {
      setState(() {
        _notifications = [];
        _appUpdate = null;
      });
    }
    _bellChanged();
    _bellPending++;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (update != null) {
        await prefs.setString('dismissed_update_id', update['id']);
      }
      if (_userEmail != null && _userEmail!.isNotEmpty) {
        try {
          await HomePage.bellClient
              .delete(Uri.parse(
                  '${ApiConfig.baseUrl}/api/connect/notifications/${Uri.encodeComponent(_userEmail!)}'))
              .timeout(http.kRequestTimeout);
        } catch (_) {}
      }
    } finally {
      _bellPending--;
      _bellChanged();
    }
  }

  Future<void> _showNotificationsSheet() async {
    // Forced, so it does not join a poll's request already on its way: the
    // list someone opens is asked for now. Offline it falls back to the last
    // copy.
    await _fetchNotifications(force: true);
    if (!mounted) return;

    final hasAny = _notifications.isNotEmpty || _appUpdate != null;
    // Empty because the list could not be fetched and none was held, not
    // because there is nothing: "You're all caught up!" would be a guess.
    final email = _userEmail ?? '';
    final unchecked = !hasAny &&
        email.isNotEmpty &&
        ApiCache.instance.failureFor(_notificationsUri(email),
                cacheKey: 'notifs:$email') !=
            null;

    await showModalBottomSheet(
      context: context,
      // SoftSheet owns the colour and the corners.
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      // StatefulBuilder because a modal sheet does not rebuild when the page
      // behind it calls setState — without it, swiping a notification away
      // would delete the row and leave it on screen.
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SoftSheet(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.notifications_rounded,
                      size: GoYoIconSize.regular, color: GoYo.accent),
                  const SizedBox(width: GoYoSpace.sm),
                  Text('Notifications',
                      style: GoYoType.heading),
                  const Spacer(),
                  if (hasAny)
                    SoftButton.tertiary(
                      label: 'Clear all',
                      compact: true,
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _clearAllNotifications();
                      },
                    ),
                ],
              ),
              const SizedBox(height: GoYoSpace.md),
              if (!hasAny)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: GoYoSpace.xxl),
                  child: Center(
                    child: Column(
                      children: [
                        SoftIconTile(
                          icon: unchecked
                              ? Icons.wifi_off_rounded
                              : Icons.notifications_off_rounded,
                          tone: SoftTone.neutral,
                          size: 56,
                        ),
                        const SizedBox(height: GoYoSpace.md),
                        Text(
                            unchecked
                                ? "Couldn't check for notifications"
                                : "You're all caught up!",
                            style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted)),
                        // What to do about it, in the empty state's own
                        // quiet voice: an error notice would be louder than a
                        // list that will fill itself on the next poll.
                        if (unchecked) ...[
                          const SizedBox(height: GoYoSpace.xs),
                          Text(
                              'Pull down on Home to try again, or check back later.',
                              textAlign: TextAlign.center,
                              style: GoYoType.caption),
                        ],
                      ],
                    ),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(ctx).size.height * 0.6),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      if (_appUpdate != null)
                        Dismissible(
                          key: ValueKey('update-${_appUpdate!['id']}'),
                          direction: DismissDirection.horizontal,
                          background:
                              _dismissBackdrop(Alignment.centerLeft),
                          secondaryBackground:
                              _dismissBackdrop(Alignment.centerRight),
                          // Remembered per device rather than deleted: the
                          // notice is app config, not a row belonging to
                          // anyone, so dismissing it means "not again on this
                          // phone".
                          onDismissed: (_) async {
                            final id = _appUpdate!['id'];
                            setSheetState(() => _appUpdate = null);
                            setState(() {});
                            final prefs =
                                await SharedPreferences.getInstance();
                            await prefs.setString('dismissed_update_id', id);
                          },
                          child: Padding(
                          padding: const EdgeInsets.only(bottom: GoYoSpace.sm),
                          child: SoftSurface(
                          depth: GoYoDepth.inset,
                          lite: true,
                          radius: GoYoRadius.control,
                          color: Color.alphaBlend(
                              GoYo.verdigris.withValues(alpha: 0.12),
                              GoYo.floatSurface),
                          ring: GoYo.accent.withValues(alpha: 0.45),
                          ringWidth: 1,
                          padding: const EdgeInsets.all(GoYoSpace.md),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.system_update_rounded,
                                  size: GoYoIconSize.regular, color: GoYo.accent),
                              const SizedBox(width: GoYoSpace.md),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                        _appUpdate!['title'] ??
                                            'App update',
                                        style: GoYoType.strongSmall),
                                    if ((_appUpdate!['body'] ?? '')
                                        .toString()
                                        .isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(_appUpdate!['body'],
                                          style: GoYoType.caption.copyWith(height: 1.35)),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        ),
                        ),
                      ..._notifications.map((n) {
                        final (icon, color, title, body) =
                            _describeNotification(n);
                        // Team notices are held apart on purpose: they stay
                        // until cleared while everything else ages out, so
                        // they should not look like a message that vanished
                        // on its own an hour later.
                        final pinned = n['pinned'] == true;
                        return Dismissible(
                          // Keyed by the server id so the right row animates
                          // out; a list index would dismiss whichever
                          // notification happened to slide into that slot.
                          key: ValueKey(n['id'] ?? identityHashCode(n)),
                          direction: DismissDirection.horizontal,
                          background: _dismissBackdrop(Alignment.centerLeft),
                          secondaryBackground:
                              _dismissBackdrop(Alignment.centerRight),
                          onDismissed: (_) {
                            // Off the list first, then tell the server. The
                            // row is already gone visually and re-adding it on
                            // a network blip would be worse than leaving it
                            // deleted — the next refresh reconciles either way.
                            // By id: a poll may have replaced the list since
                            // the sheet was built, and removing this row's own
                            // map then missed, leaving a dismissed Dismissible
                            // in the tree.
                            setSheetState(() => _notifications
                                .removeWhere((x) => x['id'] == n['id']));
                            setState(() {});
                            _dismissNotification(n);
                          },
                          child: Padding(
                          padding: const EdgeInsets.only(bottom: GoYoSpace.sm),
                          child: SoftPressable(
                          onTap: () => _openNotification(n),
                          builder: (context, s) => SoftSurface(
                          depth: GoYoDepth.inset,
                          lite: true,
                          radius: GoYoRadius.control,
                          color: pinned
                              ? Color.alphaBlend(
                                  GoYo.brass.withValues(alpha: 0.10),
                                  GoYo.floatSurface)
                              : null,
                          ring: pinned ? GoYo.brass.withValues(alpha: 0.5) : null,
                          ringWidth: 1,
                          padding: const EdgeInsets.all(GoYoSpace.md),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(icon, size: GoYoIconSize.regular, color: color),
                              const SizedBox(width: GoYoSpace.md),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(title,
                                              style: GoYoType.strongSmall),
                                        ),
                                        if (pinned)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                right: 4),
                                            child: Icon( // ignore: soft-depth -- sized to the 10px date beside it
                                                Icons.push_pin_rounded,
                                                size: 11,
                                                color: GoYo.brass),
                                          ),
                                        Text(
                                            ServerTime.day(n['created_at']),
                                            style: TextStyle(
                                                fontSize: 10,
                                                color: GoYo.textMuted)),
                                      ],
                                    ),
                                    if (body.isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(body,
                                          maxLines:
                                              n['type'] == 'place_rejected'
                                                  ? 4
                                                  : isReportReply(n)
                                                      ? null
                                                      : 2,
                                          overflow: isReportReply(n)
                                              ? TextOverflow.visible
                                              : TextOverflow.ellipsis,
                                          style: GoYoType.caption.copyWith(height: 1.3)),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        ),
                        ),
                        );
                      }),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    // Sheet closed → everything counts as viewed: the server stamps it seen
    // and keeps it an hour (pinned notices until cleared), and the update
    // notice won't show again.
    if (hasAny) await _markNotificationsViewed();
  }

  /// The way into search: a floating pill like the map's, since tapping it
  /// opens Explore rather than a keyboard here.
  Widget _buildSearchBar() {
    return SoftPressable(
      onTap: widget.onExploreTap,
      semanticLabel: 'Search spots on Explore',
      builder: (context, s) => SoftMapPill(
        pressedIn: false,
        pressed: s.pressed,
        focused: s.focused,
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.lg, vertical: GoYoSpace.md + 2),
        child: Row(
          children: [
            Icon(Icons.search_rounded,
                color: GoYo.accent, size: GoYoIconSize.regular),
            const SizedBox(width: GoYoSpace.md),
            Expanded(
              child: Text(
                'Search places, cities, or countries…',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoYoType.subtle,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title,
      {IconData? icon, VoidCallback? onSeeAll}) {
    return Padding(
      padding:
          EdgeInsets.symmetric(horizontal: GoYoLayout.sideGutterOf(context)),
      child: SoftSectionHeader(
        title: title,
        icon: icon,
        actionLabel: onSeeAll == null ? null : 'See all',
        onAction: onSeeAll,
      ),
    );
  }

  @override
  void dispose() {
    TabRefresh.request.removeListener(_onTabRefresh);
    _refresh.dispose();
    super.dispose();
  }
}

/// Home's hero: the admin-set photo, title and subtitle, and the whole card
/// opens Explore. Public so its layout can be tested at large text sizes.
class HomeHeroBanner extends StatelessWidget {
  final String title;
  final String subtitle;
  final String imageUrl;
  final VoidCallback? onExplore;

  const HomeHeroBanner({
    super.key,
    required this.title,
    required this.subtitle,
    required this.imageUrl,
    this.onExplore,
  });

  @override
  Widget build(BuildContext context) {
    final heroHeight = heroBannerHeight(
        GoYoLayout.contentWidth(MediaQuery.sizeOf(context).width) -
            GoYoSpace.xl * 2);
    // Two lines hold the title at its designed size. Scaled up it needs more,
    // and a card that grows but still ellipsises at two lines would show the
    // same half-title the fixed height used to clip (QA A-10). Android 16
    // scales large sizes non-linearly and happens to fit; iOS and older
    // Android scale straight up and do not.
    final titleLines =
        MediaQuery.textScalerOf(context).scale(GoYoType.title.fontSize ?? 22) >
                30
            ? 4
            : 2;
    return SoftPressable(
      onTap: onExplore,
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.card,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        // The photo is clipped inside the surface, so the surface's own
        // shadow still falls outside it.
        clipChild: true,
        child: Stack(
          children: [
            Positioned.fill(
              child: PlaceImage(
                path: imageUrl,
                size: ImageVariant.medium,
                width: double.infinity,
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      GoYo.abyss.withValues(alpha: 0.15),
                      GoYo.abyss.withValues(alpha: 0.78),
                    ],
                  ),
                ),
              ),
            ),
            // The words decide the card's height, never less than the photo's
            // usual height. Positioned from the bottom over a fixed-height
            // photo, they grew upward at large text and the card clipped the
            // top of the title off (QA A-10).
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: heroHeight),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                child: Align(
                  // Height only: a width factor would let the card shrink to
                  // its text under a parent that does not give it a width.
                  alignment: Alignment.bottomLeft,
                  heightFactor: 1,
                  child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: titleLines,
                    overflow: TextOverflow.ellipsis,
                    style: GoYoType.title.copyWith(color: Colors.white),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoYoType.caption.copyWith(color: Colors.white.withValues(alpha: 0.85), height: 1.3),
                    ),
                  ],
                  const SizedBox(height: 12),
                  // The whole card is the control; this is its label, drawn
                  // as the floating pill the rest of Home uses.
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: GoYoSpace.lg, vertical: GoYoSpace.sm),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(GoYoRadius.pill),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Explore now',
                          style: GoYoType.strongSmall.copyWith(color: GoYo.abyss),
                        ),
                        const SizedBox(width: GoYoSpace.xs),
                        const Icon(Icons.arrow_forward_rounded,
                            color: GoYo.abyss, size: GoYoIconSize.small),
                      ],
                    ),
                  ),
                ],
              ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryChips extends StatelessWidget {
  final List<String> categories;

  /// Called with the tapped category name — the home page pre-selects it
  /// as the Explore map filter.
  final ValueChanged<String>? onTap;

  const _CategoryChips({required this.categories, this.onTap});

  @override
  Widget build(BuildContext context) {
    // The row is the chips plus room for their shadows above and below. The
    // chip grows with the text size, so the row does too.
    final scale =
        MediaQuery.textScalerOf(context).scale(GoYoSpace.lg) / GoYoSpace.lg;
    return SizedBox(
      height: SoftChip.height * scale + GoYoSpace.lg * 2,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        // Scrolls out to the screen's edges; starts in line with the column.
        padding: EdgeInsets.symmetric(
            horizontal: GoYoLayout.sideGutterOf(context),
            vertical: GoYoSpace.lg),
        itemCount: categories.length,
        separatorBuilder: (_, _) => const SizedBox(width: GoYoSpace.md),
        itemBuilder: (context, index) {
          final cat = categories[index];
          return _HomeCategoryChip(
            label: cat,
            semanticLabel: 'Explore $cat',
            leading: CategoryIllustration.has(name: cat)
                ? CategoryIllustration(name: cat)
                : null,
            onTap: () => onTap?.call(cat),
          );
        },
      ),
    );
  }
}

/// One chip in Home's category row, drawn to the reference: a floating
/// white pill with the category's picture and a quiet label.
class _HomeCategoryChip extends StatelessWidget {
  final String label;
  final String semanticLabel;
  final Widget? leading;
  final VoidCallback onTap;

  const _HomeCategoryChip({
    required this.label,
    required this.semanticLabel,
    required this.onTap,
    this.leading,
  });

  @override
  Widget build(BuildContext context) {
    return SoftPressable(
      onTap: onTap,
      semanticLabel: semanticLabel,
      builder: (context, s) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: SoftChip.height),
        child: SoftMapPill(
          pressedIn: false,
          pressed: s.pressed,
          focused: s.focused,
          padding: EdgeInsets.fromLTRB(
              leading != null ? GoYoSpace.md : GoYoSpace.lg,
              GoYoSpace.xs,
              GoYoSpace.lg,
              GoYoSpace.xs),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leading != null) ...[
                leading!,
                const SizedBox(width: GoYoSpace.sm),
              ],
              Text(
                label,
                maxLines: 1,
                style: GoYoType.subtle
                    .copyWith(color: GoYo.ink, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HighlightsCarousel extends StatelessWidget {
  final List<dynamic> highlights;
  final String Function(String?, {String fallbackSeed}) resolveImage;

  /// Called with the tapped highlight — opens its spot on the Explore map.
  final void Function(Map<String, dynamic> highlight)? onTap;

  /// Whether Home is on screen ([HomePage.active]); autoplay runs only then.
  /// MainScreen's IndexedStack keeps a hidden tab's tickers running, and
  /// carousel_slider pauses only when its route is not current, which neither
  /// the other tabs nor the Saved and Itinerary overlays (same route) ever
  /// make it. It animated a page every 5 s behind all of them.
  final bool active;

  const _HighlightsCarousel({
    required this.highlights,
    required this.resolveImage,
    required this.active,
    this.onTap,
  });

  static const double _viewport = 0.76;

  @override
  Widget build(BuildContext context) {
    if (highlights.isEmpty) {
      return Padding(
        padding:
            EdgeInsets.symmetric(horizontal: GoYoLayout.sideGutterOf(context)),
        child: const SoftNotice.info(
          icon: Icons.auto_awesome_rounded,
          message: 'No highlights right now. Check back soon!',
        ),
      );
    }

    // Landscape cards, as in the reference: the centre card's height follows
    // its width rather than a fixed number that turned them near-square.
    final width = MediaQuery.sizeOf(context).width;
    final height = (GoYoLayout.contentWidth(width) * _viewport / 1.45)
        .clamp(170.0, 320.0);
    final many = highlights.length > 1;
    return SizedBox(
      // Room above and below for the centre card's shadow.
      height: height + GoYoSpace.md * 2,
      child: CarouselSlider(
        options: CarouselOptions(
          height: height,
          autoPlay: active && many && !GoYoMotion.calm(context),
          autoPlayInterval: const Duration(seconds: 5),
          // The centre card full size, its neighbours smaller and peeking in
          // at either side.
          enlargeCenterPage: true,
          enlargeFactor: 0.22,
          // Wider than a phone, the centre card keeps its share of the column
          // and more neighbours show at the sides.
          viewportFraction: _viewport * GoYoLayout.columnShare(width),
          // The PageView clips hard by default, which cut each slide's
          // shadow off at its edge.
          clipBehavior: Clip.none,
        ),
        items: [
          for (final hl in highlights)
            _HighlightCard(
              highlight: Map<String, dynamic>.from(hl as Map),
              imageUrl:
                  resolveImage(hl['image_url'], fallbackSeed: 'highlight'),
              onTap: () => onTap?.call(Map<String, dynamic>.from(hl)),
            ),
        ],
      ),
    );
  }
}

/// One highlight: the photo, and what and where it is.
class _HighlightCard extends StatelessWidget {
  final Map<String, dynamic> highlight;
  final String imageUrl;
  final VoidCallback onTap;

  const _HighlightCard({
    required this.highlight,
    required this.imageUrl,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final title = (highlight['title'] ?? '').toString();
    final subtitle = (highlight['subtitle'] ?? '').toString().trim();
    return SoftPressable(
      onTap: onTap,
      semanticLabel: [title, if (subtitle.isNotEmpty) subtitle].join(', '),
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.card,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        clipChild: true,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PlaceImage(path: imageUrl, size: ImageVariant.medium),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.center,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      GoYo.abyss.withValues(alpha: 0.8),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: GoYoSpace.lg,
              right: GoYoSpace.lg,
              bottom: GoYoSpace.md + 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.place_rounded,
                          color: Colors.white, size: GoYoIconSize.small),
                      const SizedBox(width: GoYoSpace.xs),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoYoType.strong.copyWith(color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                  if (subtitle.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(
                          left: GoYoIconSize.small + GoYoSpace.xs, top: 2),
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoYoType.caption.copyWith(
                            color: Colors.white.withValues(alpha: 0.88)),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Upcoming Trips": the next itinerary that hasn't finished yet — its best
/// stop's photo, a countdown, its name, route and dates. Tapping the card or
/// "View Trip" restores the plan and opens the itinerary.
class _UpcomingTripCard extends StatelessWidget {
  final Map<String, dynamic> record;
  final String imageUrl;
  final VoidCallback onView;

  const _UpcomingTripCard({
    required this.record,
    required this.imageUrl,
    required this.onView,
  });

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  static const double _imageHeight = 132;

  String _fmt(DateTime d) => '${d.day} ${_months[d.month - 1]}';

  @override
  Widget build(BuildContext context) {
    final payload = record['payload'] is Map
        ? Map<String, dynamic>.from(record['payload'])
        : <String, dynamic>{};

    final name = (record['name'] ?? '').toString().trim();
    final area = payload['area'];
    final destination = (payload['location'] ??
            payload['stay_location']?['name'] ??
            // v2 records the destination as the chosen area.
            (area is Map ? area['name'] : null) ??
            (name.isNotEmpty ? name : 'Your trip'))
        .toString();

    final start = tripDateFromPayload(payload, 'start_datetime', 'start_date');
    final end = tripDateFromPayload(payload, 'end_datetime', 'end_date');
    final dates = start == null
        ? ''
        : end == null || end == start
            ? '${_fmt(start)} ${start.year}'
            : '${_fmt(start)} – ${_fmt(end)} ${end.year}';
    final countdown = start == null
        ? 'Upcoming'
        : tripCountdownLabel(start, end, DateTime.now());
    final soon = countdown == 'Today' || countdown == 'Ongoing';
    final route = tripRouteLabel(payload, destination);

    return SoftPressable(
      onTap: onView,
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.card,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        padding: const EdgeInsets.all(GoYoSpace.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 5,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(GoYoRadius.control),
                child: PlaceImage(
                  path: imageUrl,
                  size: ImageVariant.medium,
                  height: _imageHeight,
                  width: double.infinity,
                ),
              ),
            ),
            const SizedBox(width: GoYoSpace.md),
            Expanded(
              flex: 7,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _imageHeight),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // brassInk, not the metallic: the pill's text is read.
                    SoftPill(
                      label: countdown,
                      tone: soon ? SoftTone.brass : SoftTone.accent,
                    ),
                    const SizedBox(height: GoYoSpace.sm),
                    Text(
                      name.isNotEmpty ? name : destination,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoYoType.heading,
                    ),
                    const SizedBox(height: GoYoSpace.xs),
                    _TripDetail(icon: Icons.place_outlined, text: route),
                    if (dates.isNotEmpty)
                      _TripDetail(
                          icon: Icons.calendar_today_outlined, text: dates),
                    const SizedBox(height: GoYoSpace.sm),
                    Align(
                      alignment: Alignment.centerRight,
                      child: SoftButton.secondary(
                        label: 'View Trip',
                        icon: Icons.map_outlined,
                        compact: true,
                        onPressed: onView,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One muted line on the trip card: an icon and its text.
class _TripDetail extends StatelessWidget {
  final IconData icon;
  final String text;

  const _TripDetail({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Icon(icon, size: GoYoIconSize.small, color: GoYo.textMuted),
          const SizedBox(width: GoYoSpace.xs + 2),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoYoType.caption.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown in the Upcoming Trips slot when no itinerary is coming up: the same
/// card, with a recessed tile where the photo goes and one tap to the planner.
class _PlanTripCard extends StatelessWidget {
  final VoidCallback? onPlan;

  const _PlanTripCard({this.onPlan});

  @override
  Widget build(BuildContext context) {
    return SoftPressable(
      onTap: onPlan,
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.card,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        padding: const EdgeInsets.all(GoYoSpace.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 5,
              child: SizedBox(
                height: _UpcomingTripCard._imageHeight,
                child: SoftSurface(
                  depth: GoYoDepth.inset,
                  lite: true,
                  radius: GoYoRadius.control,
                  child: Center(
                    child: Icon(Icons.add_location_alt_rounded,
                        size: GoYoIconSize.display, color: GoYo.accent),
                  ),
                ),
              ),
            ),
            const SizedBox(width: GoYoSpace.md),
            Expanded(
              flex: 7,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                    minHeight: _UpcomingTripCard._imageHeight),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SoftPill(label: 'No trip yet'),
                    const SizedBox(height: GoYoSpace.sm),
                    Text('No trip on the horizon', style: GoYoType.heading),
                    const SizedBox(height: GoYoSpace.xs),
                    Text(
                      'Build an itinerary and it will show up here.',
                      style: GoYoType.caption,
                    ),
                    const SizedBox(height: GoYoSpace.sm),
                    Align(
                      alignment: Alignment.centerRight,
                      child: SoftButton.primary(
                        label: 'Plan a trip',
                        compact: true,
                        onPressed: onPlan,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DestinationsRow extends StatelessWidget {
  final List<dynamic> destinations;
  final String Function(String?, {String fallbackSeed}) resolveImage;

  /// Auto-mode destinations are real spots — tapping opens them on Explore.
  final void Function(int placeId)? onOpenSpot;

  const _DestinationsRow({
    required this.destinations,
    required this.resolveImage,
    this.onOpenSpot,
  });

  @override
  Widget build(BuildContext context) {
    if (destinations.isEmpty) {
      return Padding(
        padding: EdgeInsets.fromLTRB(GoYoLayout.sideGutterOf(context),
            GoYoSpace.md, GoYoLayout.sideGutterOf(context), 0),
        child: Text(
          'No destinations available yet.',
          style: GoYoType.subtle,
        ),
      );
    }

    // Sized to Home's column: about two and a half cards on a phone, more on
    // a wider screen (see destinationCardWidth).
    final width = destinationCardWidth(
        GoYoLayout.contentWidth(MediaQuery.sizeOf(context).width));
    final height = width * 1.08;
    return SizedBox(
      // The cards plus room for their shadows above and below.
      height: height + GoYoSpace.lg * 2,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        // Scrolls out to the screen's edges; starts in line with the column.
        padding: EdgeInsets.symmetric(
            horizontal: GoYoLayout.sideGutterOf(context),
            vertical: GoYoSpace.lg),
        itemCount: destinations.length,
        separatorBuilder: (_, _) => const SizedBox(width: GoYoSpace.md),
        itemBuilder: (context, index) {
          final dest = destinations[index];
          final placeId = dest['place_id'];
          return _DestinationCard(
            width: width,
            height: height,
            title: (dest['title'] ?? '').toString(),
            price: (dest['price'] ?? '').toString(),
            imageUrl: resolveImage(dest['image_url'], fallbackSeed: 'dest$index'),
            rating: (dest['rating'] as num?)?.toDouble(),
            onTap: placeId is int && onOpenSpot != null
                ? () => onOpenSpot!(placeId)
                : null,
          );
        },
      ),
    );
  }
}

/// A top destination: the photo edge to edge, and its name with a rating
/// (or, for an admin-listed destination, its price line) along the bottom.
class _DestinationCard extends StatelessWidget {
  final double width;
  final double height;
  final String title;
  final String price;
  final String imageUrl;

  /// Auto-mode cards carry the spot's rating.
  final double? rating;

  /// Opens the spot on Explore (auto mode); manual cards fall back to the
  /// bookings teaser.
  final VoidCallback? onTap;

  const _DestinationCard({
    required this.width,
    required this.height,
    required this.title,
    required this.price,
    required this.imageUrl,
    this.rating,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final open = onTap ??
        () {
          Navigator.push(
            context,
            MaterialPageRoute(
              // Not const: a const page is never rebuilt, so it keeps the
              // palette it was built with (see test/route_rebuild_test.dart).
              builder: (_) => ComingSoonPage(featureName: 'Bookings'),
            ),
          );
        };
    final rated = rating != null && rating! > 0;
    final detail = rated ? rating!.toStringAsFixed(1) : price;
    return SoftPressable(
      onTap: open,
      semanticLabel: [
        title,
        if (rated) 'rated $detail' else if (detail.isNotEmpty) detail,
      ].join(', '),
      builder: (context, s) => SizedBox(
        width: width,
        height: height,
        child: SoftSurface(
          radius: GoYoRadius.card,
          pressed: s.pressed,
          ring: s.focused ? GoYo.accent : null,
          ringWidth: 2,
          clipChild: true,
          child: Stack(
            fit: StackFit.expand,
            children: [
              PlaceImage(path: imageUrl, size: ImageVariant.medium),
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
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
              Positioned(
                left: GoYoSpace.sm + 2,
                right: GoYoSpace.sm + 2,
                bottom: GoYoSpace.sm + 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.place_rounded,
                            color: Colors.white, size: GoYoIconSize.small),
                        const SizedBox(width: 3),
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoYoType.strongSmall
                                .copyWith(color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                    if (detail.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          if (rated) ...[
                            const Icon(Icons.star_rounded,
                                color: GoYo.brass, size: GoYoIconSize.small),
                            const SizedBox(width: 3),
                          ],
                          Expanded(
                            child: Text(
                              detail,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoYoType.caption.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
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

// ── Pure helpers (tested in test/home_layout_test.dart) ────────────────────


/// What the upcoming-trip card's pill says: whole days until [start], or
/// that the trip is already under way. Hours never count: a trip starting
/// tomorrow morning is "Tomorrow" at 11pm tonight.
String tripCountdownLabel(DateTime start, DateTime? end, DateTime now) {
  DateTime day(DateTime d) => DateTime(d.year, d.month, d.day);
  final today = day(now);
  final days = day(start).difference(today).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Tomorrow';
  if (days > 1) return 'In $days days';
  return 'Ongoing';
}

/// "Edinburgh → Isle of Skye": where the trip starts and where it ends.
///
/// The planner writes "Base" when no stay was named, which is not a place,
/// so [fallback] (the trip's destination) stands in for it; a trip that ends
/// where it started names the place once.
String tripRouteLabel(Map<String, dynamic> payload, String fallback) {
  String? nameOf(Object? loc) {
    final name = loc is Map ? (loc['name'] ?? '').toString().trim() : '';
    return name.isEmpty || name.toLowerCase() == 'base'
        ? null
        : shortPlaceLabel(name);
  }

  // Map names run long ("City of Edinburgh, Alba / Scotland"); the card has
  // room for the place itself.
  final start = nameOf(payload['start_location']) ?? shortPlaceLabel(fallback);
  final end = nameOf(payload['end_location']) ?? shortPlaceLabel(fallback);
  return start.toLowerCase() == end.trim().toLowerCase()
      ? start
      : '$start → $end';
}

/// The photo for a trip: the best-rated stop in [days] that has one, from
/// the spot list ([placesById]) or, on an older plan, the stop's own leg.
/// Ties go to the earlier stop. Null when no stop has a photo.
String? topSpotImage(List<dynamic> days, Map<int, PlaceModel> placesById) {
  String? best;
  var bestRating = double.negativeInfinity;
  for (final day in days) {
    if (day is! Map || day['legs'] is! List) continue;
    for (final leg in day['legs'] as List) {
      if (leg is! Map || (leg['type'] ?? leg['kind']) != 'spot') continue;
      final id = leg['place_id'];
      final place = id is int ? placesById[id] : null;
      final image = [place?.imageUrl, leg['image_url']?.toString()]
          .firstWhere((u) => u != null && u.trim().isNotEmpty,
              orElse: () => null);
      if (image == null) continue;
      final rating = place?.rating ?? 0;
      if (rating > bestRating) {
        best = image;
        bestRating = rating;
      }
    }
  }
  return best;
}

/// The heading for Home's destinations section, or null when there is no
/// section to show.
///
/// Production sent `destinations: []`, and Home still drew the heading, a "See
/// all" and "No destinations available yet." -- a section with nothing in it,
/// on every tester's Home. Like the hero and the category chips, it now only
/// appears when it has something to show, and comes back by itself once
/// destinations exist.
String? topDestinationsTitle(List<dynamic> destinations, Map destMeta) {
  if (destinations.isEmpty) return null;
  final country = (destMeta['country'] ?? '').toString();
  return destMeta['source'] == 'auto' && country.isNotEmpty
      ? 'Top Places in $country'
      : 'Top Destinations';
}

/// How wide a Top Destinations card is on a screen [screenWidth] wide: about
/// two and a half cards on a phone, more on wider screens, never narrower
/// than 120 or wider than 200.
double destinationCardWidth(double screenWidth) {
  final visible = screenWidth < 480 ? 2.5 : (screenWidth < 720 ? 3.5 : 4.5);
  final available = screenWidth - GoYoSpace.xl * 2;
  final gaps = visible.floor() * GoYoSpace.md;
  return ((available - gaps) / visible).clamp(120.0, 200.0);
}

/// How tall the hero photo is in a column [columnWidth] wide (inside its
/// gutters). A fixed 180 turned it into a strip of sky on a tablet; it now
/// grows with the column, and every phone up to 480 dp still gets 180.
double heroBannerHeight(double columnWidth) =>
    (columnWidth / 2.5).clamp(180.0, 320.0);
