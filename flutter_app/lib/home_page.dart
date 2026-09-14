import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'dart:convert';
import 'package:carousel_slider/carousel_slider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_config.dart';
import 'services/app_routing.dart';
import 'services/server_time.dart';
import 'app_theme.dart';
import 'widgets/place_image.dart';
import 'widgets/category_illustration.dart';
import 'widgets/soft.dart';
import 'coming_soon_page.dart';
import 'models/itinerary_state.dart';
import 'models/place_model.dart';
import 'services/api_cache.dart';
import 'services/app_sync.dart';
import 'services/guest_store.dart';
import 'services/local_itinerary_store.dart';
import 'services/proximity_alert_service.dart';

class HomePage extends StatefulWidget {
  final VoidCallback? onExploreTap;

  /// Opens the itinerary overlay (used by the Upcoming Trip card).
  final VoidCallback? onOpenItinerary;

  /// Switch to the Connect tab — where a tapped chat notification leads.
  final VoidCallback? onOpenConnect;

  /// Switch to the Profile tab, for notices about a place someone submitted.
  final VoidCallback? onOpenProfile;

  const HomePage({super.key, this.onExploreTap, this.onOpenItinerary,
      this.onOpenConnect, this.onOpenProfile});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  bool isLoading = true;
  bool hasError = false;
  List<dynamic> highlights = [];
  List<dynamic> destinations = [];
  Map<String, dynamic> config = {};
  // Where the Top Destinations came from: manual list or auto (top-rated
  // spots in the user's country) — auto items carry a tappable place_id.
  Map<String, dynamic> destMeta = {};
  // The next itinerary that hasn't finished yet (soonest start date).
  Map<String, dynamic>? _upcomingTrip;
  Timer? _refreshTimer;

  String userName = 'Traveler';

  // Notification centre: connections, new messages, app updates.
  String? _userEmail;
  List<Map<String, dynamic>> _notifications = [];
  Map<String, dynamic>? _appUpdate;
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
    WidgetsBinding.instance.addObserver(this);
    fetchData();
    _loadUserData();
    _startAutoRefresh();
    _fetchNotifications();
  }

  Future<void> _fetchNotifications() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _userEmail = prefs.getString('user_email');

      final notifs = <Map<String, dynamic>>[];
      if (_userEmail != null && _userEmail!.isNotEmpty) {
        final res = await http.get(Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/notifications/${Uri.encodeComponent(_userEmail!)}?unseen_only=true'));
        if (res.statusCode == 200) {
          notifs.addAll((json.decode(res.body)['notifications'] as List)
              .map((e) => Map<String, dynamic>.from(e)));
        }
      }

      // App update notice — shown once per device.
      Map<String, dynamic>? update;
      final upRes = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/app/app-updates'));
      if (upRes.statusCode == 200) {
        final updates = (json.decode(upRes.body)['updates'] as List);
        if (updates.isNotEmpty) {
          final u = Map<String, dynamic>.from(updates.first);
          final dismissed = prefs.getString('dismissed_update_id');
          if (dismissed != u['id']) update = u;
        }
      }

      if (mounted) {
        setState(() {
          _notifications = notifs;
          _appUpdate = update;
        });
      }
    } catch (e) {
      debugPrint('Error fetching notifications: $e');
    }
  }

  /// Viewing consumes: message notifications are deleted server-side, the
  /// app-update notice is remembered as dismissed on this device.
  Future<void> _markNotificationsViewed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_appUpdate != null) {
        await prefs.setString('dismissed_update_id', _appUpdate!['id']);
      }
      if (_userEmail != null && _userEmail!.isNotEmpty) {
        await http.post(Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/notifications/${Uri.encodeComponent(_userEmail!)}/seen'));
      }
    } catch (_) {}
    if (mounted) {
      setState(() {
        // Not cleared: viewing no longer deletes anything. The list is
        // refetched on the next open, where the server decides what is still
        // within its hour and what is pinned.
        _appUpdate = null;
      });
    }
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString('first_name') ?? 'Traveler';

    final parts = name.split(' ');
    final firstName = parts.isNotEmpty && parts.first.isNotEmpty ? parts.first : 'Traveler';

    if (mounted) {
      setState(() {
        userName = firstName;
      });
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
    final data = json.decode(body);
    setState(() {
      highlights = data['highlights'] ?? [];
      destinations = data['destinations'] ?? [];
      destMeta = Map<String, dynamic>.from(data['dest_meta'] ?? {});
      config = data['config'] ?? {};
      isLoading = false;
      hasError = false;
    });
  }

  Future<void> fetchData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email') ?? '';
      final pos = await _quietPosition();

      final params = <String, String>{
        // ~1 km precision keeps the cache key stable between fetches and
        // is plenty for country-level top destinations.
        if (pos != null) 'lat': pos.latitude.toStringAsFixed(2),
        if (pos != null) 'lon': pos.longitude.toStringAsFixed(2),
        if (email.isNotEmpty) 'email': email,
      };
      final query = params.isEmpty
          ? ''
          : '?${params.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&')}';

      // Stale-while-revalidate: the feed paints instantly from the last
      // copy (even on a cold start) and refreshes in the background.
      final body = await ApiCache.instance.get(
        Uri.parse('${ApiConfig.baseUrl}/api/app/home$query'),
        ttl: const Duration(minutes: 2),
        persist: true,
        onRefresh: _applyHome,
      );
      if (!mounted) return;
      if (body != null) {
        _applyHome(body);
      } else {
        setState(() {
          isLoading = false;
          hasError = highlights.isEmpty && destinations.isEmpty;
        });
      }
    } catch (e) {
      debugPrint('Error fetching home data: $e');
      if (!mounted) return;
      setState(() {
        isLoading = false;
        hasError = highlights.isEmpty && destinations.isEmpty;
      });
    }
    _loadUpcomingTrip();
  }

  // ── Upcoming Trip (the itinerary coming next) ─────────────────────────

  /// Finds the next itinerary that hasn't ended yet across every source:
  /// device-local saves, guest history, and (when signed in) server history.
  Future<void> _loadUpcomingTrip() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email');

      final records = <Map<String, dynamic>>[...await LocalItineraryStore.list()];
      if (email == null || email.isEmpty) {
        records.addAll(await GuestStore.history());
      } else {
        try {
          // Same cached entry the history sheet uses — one download serves
          // both the upcoming-trip card and the sheet.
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
    } catch (e) {
      debugPrint('Error loading upcoming trip: $e');
    }
  }

  /// Loads the upcoming itinerary into the shared planner state and opens
  /// the itinerary view — same restore path as the planner's History sheet.
  void _openUpcomingTrip() {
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
    g.completedDays
      ..clear()
      ..addAll((rec['completed_days'] as List? ?? []).cast<int>());
    // Server records have positive ids; device-local saves are negative.
    final id = rec['id'];
    g.activeHistoryId = (id is int && id > 0) ? id : null;
    // The trip's own answers -- area, dates, daily window -- so "Edit trip"
    // shows what it was built from instead of an empty questionnaire.
    restoreTripAnswers(g.lastPayload);
    ProximityAlertService.instance.syncWithPlan();
    widget.onOpenItinerary?.call();
  }

  /// Jump to the Explore tab and open the given spot (map + detail sheet).
  void _openSpotOnExplore(int placeId) {
    ExploreFocus.instance.openPlace(placeId);
    widget.onExploreTap?.call();
  }

  String get _greeting {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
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

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      // The page's own shape, recessed, rather than a spinner in an empty
      // screen: the traveller sees where things will land, and nothing jumps
      // when they do. Static on purpose (see widgets/soft.dart, rule 4).
      return Container(
        color: GoYo.ground,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                GoYoSpace.xl, GoYoSpace.lg, GoYoSpace.xl, 0),
            child: Semantics(
              label: 'Loading',
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SoftSkeleton(width: 120, height: 14),
                  SizedBox(height: GoYoSpace.sm),
                  SoftSkeleton(width: 180, height: 28),
                  SizedBox(height: GoYoSpace.xl),
                  SoftSkeleton(height: 52),
                  SizedBox(height: GoYoSpace.xxl),
                  SoftSkeleton(height: 180, radius: GoYoRadius.card),
                  SizedBox(height: GoYoSpace.xxl),
                  Row(children: [
                    SoftSkeleton(width: 96, height: 40, radius: GoYoRadius.pill),
                    SizedBox(width: GoYoSpace.sm),
                    SoftSkeleton(width: 128, height: 40, radius: GoYoRadius.pill),
                    SizedBox(width: GoYoSpace.sm),
                    SoftSkeleton(width: 88, height: 40, radius: GoYoRadius.pill),
                  ]),
                  SizedBox(height: GoYoSpace.section),
                  SoftSkeleton(height: 120, radius: GoYoRadius.card),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (hasError) {
      return Container(
        color: GoYo.ground,
        child: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xl),
              child: SoftNotice.error(
                icon: Icons.wifi_off_rounded,
                title: "We couldn't reach GoYo",
                message: 'Check your connection and try again.',
                action: SoftButton.primary(
                  label: 'Try again',
                  icon: Icons.refresh_rounded,
                  compact: true,
                  onPressed: () {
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
      child: SafeArea(
        child: RefreshIndicator(
          color: GoYo.accent,
          onRefresh: fetchData,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(top: GoYoSpace.lg, bottom: 110),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xl),
                  child: _buildHeader(),
                ),
                const SizedBox(height: GoYoSpace.xl),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xl),
                  child: _buildSearchBar(),
                ),
                const SizedBox(height: GoYoSpace.xxl),
                if (heroImage.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xl),
                    child: _HeroBanner(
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
                _sectionHeader('Highlights'),
                const SizedBox(height: GoYoSpace.lg),
                _HighlightsCarousel(
                  highlights: highlights,
                  resolveImage: _resolveImage,
                  onTap: (hl) {
                    final placeId = hl['place_id'];
                    if (placeId is int) {
                      _openSpotOnExplore(placeId);
                    } else {
                      widget.onExploreTap?.call();
                    }
                  },
                ),
                const SizedBox(height: GoYoSpace.section),
                _sectionHeader('Upcoming Trip'),
                const SizedBox(height: GoYoSpace.lg),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xl),
                  child: _upcomingTrip != null
                      ? _UpcomingTripCard(
                          record: _upcomingTrip!,
                          onView: _openUpcomingTrip,
                        )
                      : _PlanTripCard(onPlan: widget.onOpenItinerary),
                ),
                const SizedBox(height: GoYoSpace.section),
                _sectionHeader(
                  destMeta['source'] == 'auto' &&
                          (destMeta['country'] ?? '').toString().isNotEmpty
                      ? 'Top in ${destMeta['country']}'
                      : 'Top Destinations',
                ),
                // The card row carries its own shadow room.
                const SizedBox(height: GoYoSpace.xs),
                _DestinationsRow(
                  destinations: destinations,
                  resolveImage: _resolveImage,
                  onOpenSpot: _openSpotOnExplore,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _greeting,
                style: GoYoType.body.copyWith(color: GoYo.textMuted),
              ),
              const SizedBox(height: 3),
              Text(
                userName,
                overflow: TextOverflow.ellipsis,
                style: GoYoType.display,
              ),
            ],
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
              circle: true,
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
          'You and ${other['first_name'] ?? 'a traveller'} are now connected — say hi!',
        );
      case 'message':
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
        return (
          Icons.campaign_rounded,
          GoYo.brass,
          payload['title']?.toString() ?? 'A note from GoYo',
          payload['body']?.toString() ?? '',
        );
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
  /// message, so there is nowhere else to go.
  void _openNotification(Map<String, dynamic> n) {
    final payload = n['payload'] is Map
        ? Map<String, dynamic>.from(n['payload'])
        : <String, dynamic>{};
    switch (n['type']) {
      case 'match':
      case 'message':
        final id = payload['match_id'];
        if (id is int) {
          AppRouting.goToChat(id);
        } else {
          AppRouting.goToChatsList();
        }
        widget.onOpenConnect?.call();
        break;
      case 'intro':
        // Intros live in the Chats list; there is no conversation to open yet.
        AppRouting.goToChatsList();
        widget.onOpenConnect?.call();
        break;
      case 'place_rejected':
        widget.onOpenProfile?.call();
        break;
      default:
        return;   // team notices stay put
    }
    Navigator.of(context).maybePop();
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
    final id = n['id'];
    if (id == null || _userEmail == null || _userEmail!.isEmpty) return;
    try {
      await http.delete(Uri.parse(
          '${ApiConfig.baseUrl}/api/connect/notifications/'
          '${Uri.encodeComponent(_userEmail!)}/$id'));
    } catch (_) {}
  }

  /// Clear the list by hand. The only thing that removes a pinned team notice,
  /// and the reason those can safely outlive the one-hour grace period.
  Future<void> _clearAllNotifications() async {
    final prefs = await SharedPreferences.getInstance();
    if (_appUpdate != null) {
      await prefs.setString('dismissed_update_id', _appUpdate!['id']);
    }
    if (_userEmail != null && _userEmail!.isNotEmpty) {
      try {
        await http.delete(Uri.parse(
            '${ApiConfig.baseUrl}/api/connect/notifications/${Uri.encodeComponent(_userEmail!)}'));
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _notifications = [];
        _appUpdate = null;
      });
    }
  }

  Future<void> _showNotificationsSheet() async {
    await _fetchNotifications();
    if (!mounted) return;

    final hasAny = _notifications.isNotEmpty || _appUpdate != null;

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
                        const SoftIconTile(
                          icon: Icons.notifications_off_rounded,
                          tone: SoftTone.neutral,
                          size: 56,
                        ),
                        const SizedBox(height: GoYoSpace.md),
                        Text("You're all caught up!",
                            style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted)),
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
                            setSheetState(() => _notifications.remove(n));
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
                                                  : 2,
                                          overflow: TextOverflow.ellipsis,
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

    // Sheet closed → everything counts as viewed: messages/intros are
    // deleted server-side, the update notice won't show again.
    if (hasAny) await _markNotificationsViewed();
  }

  /// Looks like a field because it is the way into search — recessed, with
  /// the edge a field carries — but it opens Explore rather than a keyboard.
  Widget _buildSearchBar() {
    return SoftPressable(
      onTap: widget.onExploreTap,
      semanticLabel: 'Search spots on Explore',
      builder: (context, s) => SoftSurface(
        depth: GoYoDepth.inset,
        edge: true,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        radius: GoYoRadius.control,
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.lg, vertical: GoYoSpace.lg - 2),
        child: Row(
          children: [
            Icon(Icons.search_rounded,
                color: GoYo.accent, size: GoYoIconSize.regular),
            const SizedBox(width: GoYoSpace.md),
            Expanded(
              child: Text(
                'Where do you want to go?',
                style: GoYoType.body.copyWith(color: GoYo.textMuted),
              ),
            ),
            Icon(Icons.tune_rounded,
                color: GoYo.ink, size: GoYoIconSize.regular),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: GoYoSpace.xl),
      child: SoftSectionHeader(title: title),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      fetchData();
      _fetchNotifications();
    }
  }

  void _startAutoRefresh() {
    _refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) {
        fetchData();
        // The bell used to be refreshed only once, in initState, because
        // Connect's WebSocket was open from launch and pushed anything new.
        // Connect is no longer built until it is opened, so without this a
        // message that arrives while you sit on Home is never noticed.
        _fetchNotifications();
      }
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

class _HeroBanner extends StatelessWidget {
  final String title;
  final String subtitle;
  final String imageUrl;
  final VoidCallback? onExplore;

  const _HeroBanner({
    required this.title,
    required this.subtitle,
    required this.imageUrl,
    this.onExplore,
  });

  @override
  Widget build(BuildContext context) {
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
            PlaceImage(
              path: imageUrl,
              size: ImageVariant.medium,
              height: 180,
              width: double.infinity,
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
            Positioned(
              left: 18,
              right: 18,
              bottom: 16,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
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
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: GoYo.verdigris,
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
    // The row is the chips plus room for their shadows above and below: a
    // horizontal list clips to its own height, and a 44px row had been
    // cutting every chip's shadow off flat. The chip grows with the text
    // size, so the row does too, or large text would clip the chip itself.
    final scale =
        MediaQuery.textScalerOf(context).scale(GoYoSpace.lg) / GoYoSpace.lg;
    return SizedBox(
      height: SoftChip.height * scale + GoYoSpace.lg * 2,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.xl, vertical: GoYoSpace.lg),
        itemCount: categories.length,
        separatorBuilder: (_, _) => const SizedBox(width: GoYoSpace.sm),
        itemBuilder: (context, index) {
          final cat = categories[index];
          return SoftChip(
            label: cat,
            semanticLabel: 'Explore $cat',
            illustration: CategoryIllustration.has(name: cat)
                ? CategoryIllustration(name: cat)
                : null,
            onTap: () => onTap?.call(cat),
          );
        },
      ),
    );
  }
}

class _HighlightsCarousel extends StatefulWidget {
  final List<dynamic> highlights;
  final String Function(String?, {String fallbackSeed}) resolveImage;

  /// Called with the tapped highlight — opens its spot on the Explore map.
  final void Function(Map<String, dynamic> highlight)? onTap;

  const _HighlightsCarousel({
    required this.highlights,
    required this.resolveImage,
    this.onTap,
  });

  @override
  State<_HighlightsCarousel> createState() => _HighlightsCarouselState();
}

class _HighlightsCarouselState extends State<_HighlightsCarousel> {
  int _current = 0;

  @override
  Widget build(BuildContext context) {
    if (widget.highlights.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: GoYoSpace.xl),
        child: SoftNotice.info(
          icon: Icons.auto_awesome_rounded,
          message: 'No highlights right now. Check back soon!',
        ),
      );
    }

    return Column(
      children: [
        CarouselSlider(
          options: CarouselOptions(
            height: 210,
            autoPlay: widget.highlights.length > 1,
            autoPlayInterval: const Duration(seconds: 5),
            enlargeCenterPage: true,
            enlargeFactor: 0.18,
            viewportFraction: 0.86,
            // The PageView clips hard by default, which cut each slide's
            // shadow off at its edge.
            clipBehavior: Clip.none,
            onPageChanged: (index, _) => setState(() => _current = index),
          ),
          items: widget.highlights.map((hl) {
            final imageUrl =
                widget.resolveImage(hl['image_url'], fallbackSeed: 'highlight');
            return SoftPressable(
              onTap: () =>
                  widget.onTap?.call(Map<String, dynamic>.from(hl as Map)),
              builder: (context, s) => SoftSurface(
              radius: GoYoRadius.card,
              pressed: s.pressed,
              ring: s.focused ? GoYo.accent : null,
              ringWidth: 2,
              clipChild: true,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  PlaceImage(
                    path: imageUrl,
                    size: ImageVariant.medium,
                  ),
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
                    left: 16,
                    right: 16,
                    bottom: 14,
                    child: Row(
                      children: [
                        const Icon(Icons.local_fire_department_rounded,
                            color: GoYo.brass, size: GoYoIconSize.regular),
                        const SizedBox(width: GoYoSpace.sm),
                        Expanded(
                          child: Text(
                            hl['title'] ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoYoType.heading.copyWith(color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: GoYoSpace.lg),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(widget.highlights.length, (index) {
            final active = index == _current;
            return AnimatedContainer(
              duration: GoYoMotion.quick,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: active ? 20 : 7,
              height: 7,
              decoration: BoxDecoration(
                // GoYo.line all but vanished on the soft ground (1.05:1).
                color: active
                    ? GoYo.accent
                    : GoYo.lineStrong.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(4),
              ),
            );
          }),
        ),
      ],
    );
  }
}

/// "Upcoming Trip": the next itinerary that hasn't finished yet. Shows the
/// destination, dates and plan size; tapping it restores the plan into the
/// planner and opens the itinerary view.
class _UpcomingTripCard extends StatelessWidget {
  final Map<String, dynamic> record;
  final VoidCallback onView;

  const _UpcomingTripCard({required this.record, required this.onView});

  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  String _fmt(DateTime d) => '${d.day} ${_months[d.month - 1]}';

  @override
  Widget build(BuildContext context) {
    final payload = record['payload'] is Map
        ? Map<String, dynamic>.from(record['payload'])
        : <String, dynamic>{};
    final plan = record['plan'] is Map
        ? Map<String, dynamic>.from(record['plan'])
        : <String, dynamic>{};

    final name = (record['name'] ?? '').toString();
    final area = payload['area'];
    final destination = (payload['location'] ??
            payload['stay_location']?['name'] ??
            // v2 records the destination as the chosen area.
            (area is Map ? area['name'] : null) ??
            (name.isNotEmpty ? name : 'Your trip'))
        .toString();

    final trip = Map<String, dynamic>.from(payload);
    final start = tripDateFromPayload(trip, 'start_datetime', 'start_date');
    final end = tripDateFromPayload(trip, 'end_datetime', 'end_date');
    final dates = start == null
        ? ''
        : end == null
            ? _fmt(start)
            : '${_fmt(start)} — ${_fmt(end)}';

    final days = (plan['days'] as List? ?? []);
    // Both plan shapes key a day's stops as 'legs'; 'items' never existed, so
    // this counted zero for every trip there has ever been. A day's legs are
    // not all sightseeing though -- travel, meals and the base bookends are
    // legs too, so counting them all called a seven-spot trip "26 spots".
    // v1 types a leg with `type`, v2 with `kind`; both say 'spot'.
    final spots = countSpotLegs(days);
    final today = DateTime.now();
    final startsToday = start != null &&
        DateTime(start.year, start.month, start.day) ==
            DateTime(today.year, today.month, today.day);
    final started = start != null && start.isBefore(today) && !startsToday;

    return SoftPressable(
      onTap: onView,
      builder: (context, s) => SoftSurface(
        radius: GoYoRadius.card,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        padding: const EdgeInsets.all(GoYoSpace.lg),
        child: Column(
          children: [
            Row(
              children: [
                const SoftIconTile(icon: Icons.route_rounded, size: 44),
                const SizedBox(width: GoYoSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        destination,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoYoType.heading,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        [
                          if (days.isNotEmpty)
                            '${days.length} day${days.length == 1 ? '' : 's'}',
                          if (spots > 0) '$spots spots',
                        ].join(' · '),
                        style: GoYoType.strongSmall.copyWith(color: GoYo.textMuted),
                      ),
                    ],
                  ),
                ),
                // brassInk, not the metallic: the pill's text has to be read.
                SoftPill(
                  label: startsToday
                      ? 'Today!'
                      : started
                          ? 'Ongoing'
                          : 'Upcoming',
                  tone: (started || startsToday)
                      ? SoftTone.brass
                      : SoftTone.accent,
                ),
              ],
            ),
            const SizedBox(height: GoYoSpace.lg),
            Container(height: 1, color: GoYo.line),
            const SizedBox(height: GoYoSpace.md),
            Row(
              children: [
                Icon(Icons.calendar_month_rounded,
                    size: GoYoIconSize.small, color: GoYo.textMuted),
                const SizedBox(width: GoYoSpace.sm),
                Expanded(
                  child: Text(
                    dates,
                    style: GoYoType.strongSmall,
                  ),
                ),
                SoftButton.primary(
                  label: 'View itinerary',
                  compact: true,
                  onPressed: onView,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Shown in the Upcoming Trip slot when no itinerary is coming up —
/// one tap opens the trip planner.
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
        padding: const EdgeInsets.all(GoYoSpace.lg),
        child: Row(
          children: [
            const SoftIconTile(icon: Icons.add_location_alt_rounded, size: 44),
            const SizedBox(width: GoYoSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'No trip on the horizon',
                    style: GoYoType.strong,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Build an itinerary and it will show up here.',
                    style: GoYoType.caption,
                  ),
                ],
              ),
            ),
            const SizedBox(width: GoYoSpace.sm),
            SoftButton.primary(
              label: 'Plan a trip',
              compact: true,
              onPressed: onPlan,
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
        padding: const EdgeInsets.fromLTRB(
            GoYoSpace.xl, GoYoSpace.md, GoYoSpace.xl, 0),
        child: Text(
          'No destinations available yet.',
          style: GoYoType.subtle,
        ),
      );
    }

    return SizedBox(
      // The cards plus shadow room above and below: the list clips to its
      // own height.
      height: 244 + GoYoSpace.lg * 2,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.xl, vertical: GoYoSpace.lg),
        itemCount: destinations.length,
        separatorBuilder: (_, _) => const SizedBox(width: GoYoSpace.lg),
        itemBuilder: (context, index) {
          final dest = destinations[index];
          final placeId = dest['place_id'];
          return _DestinationCard(
            title: dest['title'] ?? '',
            price: dest['price'] ?? '',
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

class _DestinationCard extends StatelessWidget {
  final String title;
  final String price;
  final String imageUrl;

  /// Auto-mode cards carry the spot's rating (shown instead of "Popular").
  final double? rating;

  /// Opens the spot on Explore (auto mode); manual cards fall back to the
  /// bookings teaser.
  final VoidCallback? onTap;

  const _DestinationCard({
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
    return SoftPressable(
      onTap: open,
      builder: (context, s) => SizedBox(
        width: 165,
        child: SoftSurface(
        radius: GoYoRadius.card,
        pressed: s.pressed,
        ring: s.focused ? GoYo.accent : null,
        ringWidth: 2,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(GoYoRadius.card)),
                  child: PlaceImage(
                    path: imageUrl,
                    size: ImageVariant.medium,
                    height: 120,
                    width: double.infinity,
                  ),
                ),
                Positioned(
                  top: 10,
                  right: 10,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(
                      color: GoYo.abyss.withValues(alpha: 0.82),
                      borderRadius: BorderRadius.circular(GoYoRadius.card),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.star_rounded,
                            color: GoYo.brass, size: GoYoIconSize.small),
                        const SizedBox(width: 3),
                        Text(
                          rating != null && rating! > 0
                              ? rating!.toStringAsFixed(1)
                              : 'Popular',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  GoYoSpace.md, GoYoSpace.md, GoYoSpace.md, GoYoSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoYoType.strongSmall,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    price,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoYoType.strongSmall.copyWith(color: GoYo.accent),
                  ),
                  const SizedBox(height: GoYoSpace.md),
                  // A real button now. It was a painted Container that looked
                  // like one and did nothing a screen reader could find.
                  SoftButton.secondary(
                    // Auto-mode cards are real spots on the map;
                    // manual cards keep the bookings teaser.
                    label: onTap != null ? 'View spot' : 'Book now',
                    compact: true,
                    expand: true,
                    onPressed: open,
                  ),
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
