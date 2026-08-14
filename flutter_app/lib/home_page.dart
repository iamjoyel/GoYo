import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'services/secure_http.dart' as http;  // pinned client (SSL pinning + sanitizers)
import 'dart:convert';
import 'package:carousel_slider/carousel_slider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_config.dart';
import 'services/app_routing.dart';
import 'app_theme.dart';
import 'coming_soon_page.dart';
import 'models/itinerary_state.dart';
import 'models/place_model.dart';
import 'services/api_cache.dart';
import 'services/app_sync.dart';
import 'services/guest_store.dart';
import 'services/local_itinerary_store.dart';
import 'services/proximity_alert_service.dart';

/// Theme-aware CTA style for the home page's filled buttons. Navy with
/// white text in light mode; teal with navy text in dark mode (a navy fill
/// disappears against the dark background, and the M3 default foreground
/// for a custom fill is unreadable in dark mode).
ButtonStyle _ctaButtonStyle({EdgeInsetsGeometry? padding, double radius = 14}) {
  return FilledButton.styleFrom(
    backgroundColor: GoYo.dark ? GoYo.teal : GoYo.navy,
    foregroundColor: GoYo.dark ? GoYo.navy : Colors.white,
    padding: padding,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
    ),
  );
}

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
        final startStr = payload['start_datetime'] as String?;
        if (startStr == null) continue;
        DateTime start;
        try {
          start = DateTime.parse(startStr);
        } catch (_) {
          continue;
        }
        DateTime end = start;
        final endStr = payload['end_datetime'] as String?;
        if (endStr != null) {
          try {
            end = DateTime.parse(endStr);
          } catch (_) {}
        }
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
    try {
      final s = g.lastPayload?['start_datetime'] as String?;
      final e = g.lastPayload?['end_datetime'] as String?;
      if (s != null) g.startDate = DateTime.parse(s.split('T')[0]);
      if (e != null) g.endDate = DateTime.parse(e.split('T')[0]);
    } catch (_) {}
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

  String _resolveImage(String? url, {String fallbackSeed = 'travel'}) {
    var resolved = url ?? 'https://picsum.photos/seed/$fallbackSeed/1200/800';
    if (resolved.startsWith('/')) {
      resolved = '${ApiConfig.baseUrl}$resolved';
    }
    return resolved;
  }

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return Container(
        color: GoYo.bg,
        child: const Center(
          child: CircularProgressIndicator(color: GoYo.tealDark),
        ),
      );
    }

    if (hasError) {
      return Container(
        color: GoYo.bg,
        child: SafeArea(
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.wifi_off_rounded, size: 56, color: GoYo.textMuted),
                const SizedBox(height: 16),
                Text(
                  "We couldn't reach GoYo",
                  style: GoogleFonts.inter(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: GoYo.ink,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Check your connection and try again.',
                  style: TextStyle(color: GoYo.textMuted),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () {
                    setState(() => isLoading = true);
                    fetchData();
                  },
                  style: _ctaButtonStyle(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 28, vertical: 14),
                  ),
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                  label: const Text('Try again', style: TextStyle(fontWeight: FontWeight.w700)),
                ),
              ],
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
      color: GoYo.bg,
      child: SafeArea(
        child: RefreshIndicator(
          color: GoYo.tealDark,
          onRefresh: fetchData,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(top: 16, bottom: 110),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: _buildHeader(),
                ),
                const SizedBox(height: 18),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: _buildSearchBar(),
                ),
                const SizedBox(height: 22),
                if (heroImage.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: _HeroBanner(
                      title: heroTitle,
                      subtitle: heroSubtitle,
                      imageUrl: _resolveImage(heroImage, fallbackSeed: 'hero'),
                      onExplore: widget.onExploreTap,
                    ),
                  ),
                  const SizedBox(height: 22),
                ],
                if (categories.isNotEmpty) ...[
                  _CategoryChips(
                    categories: categories,
                    onTap: (name) {
                      ExploreFocus.instance.openCategory(name);
                      widget.onExploreTap?.call();
                    },
                  ),
                  const SizedBox(height: 26),
                ],
                _sectionHeader('Highlights'),
                const SizedBox(height: 14),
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
                const SizedBox(height: 26),
                _sectionHeader('Upcoming Trip'),
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: _upcomingTrip != null
                      ? _UpcomingTripCard(
                          record: _upcomingTrip!,
                          onView: _openUpcomingTrip,
                        )
                      : _PlanTripCard(onPlan: widget.onOpenItinerary),
                ),
                const SizedBox(height: 26),
                _sectionHeader(
                  destMeta['source'] == 'auto' &&
                          (destMeta['country'] ?? '').toString().isNotEmpty
                      ? 'Top in ${destMeta['country']}'
                      : 'Top Destinations',
                ),
                const SizedBox(height: 14),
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
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: GoYo.textMuted,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                userName,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  color: GoYo.ink,
                  letterSpacing: -0.5,
                ),
              ),
            ],
          ),
        ),
        // Notification bell: connections, new messages, app updates.
        GestureDetector(
          onTap: _showNotificationsSheet,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: GoYo.card,
              shape: BoxShape.circle,
              border: Border.all(color: GoYo.line),
              boxShadow: GoYo.softShadow,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  _notifCount > 0
                      ? Icons.notifications_rounded
                      : Icons.notifications_none_rounded,
                  size: 22,
                  color: _notifCount > 0 ? GoYo.tealDark : GoYo.ink,
                ),
                if (_notifCount > 0)
                  Positioned(
                    top: 7,
                    right: 7,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4.5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: GoYo.danger,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: GoYo.card, width: 1.5),
                      ),
                      child: Text(
                        _notifCount > 9 ? '9+' : '$_notifCount',
                        style: const TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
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
          GoYo.tealDark,
          'New connection',
          'You and ${other['first_name'] ?? 'a traveller'} are now connected — say hi!',
        );
      case 'message':
        return (
          Icons.chat_bubble_rounded,
          GoYo.tealDark,
          'New message',
          payload['text']?.toString() ?? 'You have a new message.',
        );
      case 'intro':
        return (
          Icons.waving_hand_rounded,
          GoYo.amber,
          'Intro message',
          payload['text']?.toString() ?? 'Someone said hi without connecting.',
        );
      case 'admin':
        return (
          Icons.campaign_rounded,
          GoYo.amber,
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
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        alignment: align,
        decoration: BoxDecoration(
          color: GoYo.danger.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(Icons.delete_sweep_rounded, size: 19, color: GoYo.danger),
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
      backgroundColor: GoYo.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      // StatefulBuilder because a modal sheet does not rebuild when the page
      // behind it calls setState — without it, swiping a notification away
      // would delete the row and leave it on screen.
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.notifications_rounded,
                      size: 20, color: GoYo.tealDark),
                  const SizedBox(width: 8),
                  Text('Notifications',
                      style: GoogleFonts.inter(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink)),
                  const Spacer(),
                  if (hasAny)
                    TextButton(
                      style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _clearAllNotifications();
                      },
                      child: Text('Clear all',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: GoYo.tealDark)),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (!hasAny)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Column(
                      children: [
                        Icon(Icons.notifications_off_rounded,
                            size: 36, color: GoYo.textMuted),
                        const SizedBox(height: 10),
                        Text("You're all caught up!",
                            style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: GoYo.textMuted)),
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
                          child: Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: GoYo.teal.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color:
                                    GoYo.teal.withValues(alpha: 0.45)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.system_update_rounded,
                                  size: 20, color: GoYo.tealDark),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                        _appUpdate!['title'] ??
                                            'App update',
                                        style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w800,
                                            color: GoYo.ink)),
                                    if ((_appUpdate!['body'] ?? '')
                                        .toString()
                                        .isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(_appUpdate!['body'],
                                          style: TextStyle(
                                              fontSize: 12,
                                              color: GoYo.textMuted,
                                              height: 1.35)),
                                    ],
                                  ],
                                ),
                              ),
                            ],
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
                          child: GestureDetector(
                          onTap: () => _openNotification(n),
                          child: Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: pinned
                                ? GoYo.amber.withValues(alpha: 0.10)
                                : GoYo.bg,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: pinned
                                    ? GoYo.amber.withValues(alpha: 0.5)
                                    : GoYo.line),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(icon, size: 19, color: color),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(title,
                                              style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight:
                                                      FontWeight.w800,
                                                  color: GoYo.ink)),
                                        ),
                                        if (pinned)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                right: 4),
                                            child: Icon(
                                                Icons.push_pin_rounded,
                                                size: 11,
                                                color: GoYo.amber),
                                          ),
                                        Text(
                                            (n['created_at'] ?? '')
                                                .toString()
                                                .split(' ')
                                                .first,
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
                                          style: TextStyle(
                                              fontSize: 12,
                                              color: GoYo.textMuted,
                                              height: 1.3)),
                                    ],
                                  ],
                                ),
                              ),
                            ],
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
      ),
    );

    // Sheet closed → everything counts as viewed: messages/intros are
    // deleted server-side, the update notice won't show again.
    if (hasAny) await _markNotificationsViewed();
  }

  Widget _buildSearchBar() {
    return GestureDetector(
      onTap: widget.onExploreTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: GoYo.line),
          boxShadow: GoYo.softShadow,
        ),
        child: Row(
          children: [
            Icon(Icons.search_rounded, color: GoYo.tealDark, size: 22),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'Where do you want to go?',
                style: TextStyle(color: GoYo.textMuted, fontSize: 14.5),
              ),
            ),
            Icon(Icons.tune_rounded, color: GoYo.ink, size: 20),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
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
          Text(
            title,
            style: GoogleFonts.inter(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: GoYo.ink,
              letterSpacing: -0.3,
            ),
          ),
        ],
      ),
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
    return GestureDetector(
      onTap: onExplore,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Stack(
          children: [
            Image.network(
              imageUrl,
              height: 180,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                height: 180,
                color: GoYo.navy,
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      GoYo.navy.withValues(alpha: 0.15),
                      GoYo.navy.withValues(alpha: 0.78),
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
                    style: GoogleFonts.inter(
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      letterSpacing: -0.3,
                      height: 1.15,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.white.withValues(alpha: 0.85),
                        height: 1.3,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: GoYo.teal,
                      borderRadius: BorderRadius.circular(30),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Explore now',
                          style: TextStyle(
                            color: GoYo.navy,
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                          ),
                        ),
                        SizedBox(width: 4),
                        Icon(Icons.arrow_forward_rounded,
                            color: GoYo.navy, size: 15),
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

  static const _icons = {
    'beach': Icons.beach_access_rounded,
    'mountains': Icons.terrain_rounded,
    'mountain': Icons.terrain_rounded,
    'city': Icons.location_city_rounded,
    'forest': Icons.forest_rounded,
    'desert': Icons.wb_sunny_rounded,
    'island': Icons.tsunami_rounded,
    'lake': Icons.water_rounded,
  };

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: categories.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, index) {
          final cat = categories[index];
          final icon = _icons[cat.toLowerCase().trim()] ?? Icons.explore_rounded;
          return GestureDetector(
            onTap: () => onTap?.call(cat),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: GoYo.card,
                borderRadius: BorderRadius.circular(30),
                border: Border.all(color: GoYo.line),
                boxShadow: GoYo.softShadow,
              ),
              child: Row(
                children: [
                  Icon(icon, size: 17, color: GoYo.tealDark),
                  const SizedBox(width: 7),
                  Text(
                    cat,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: GoYo.ink,
                    ),
                  ),
                ],
              ),
            ),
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
      return Container(
        margin: const EdgeInsets.symmetric(horizontal: 20),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: GoYo.line),
        ),
        child: Center(
          child: Text(
            'No highlights right now. Check back soon!',
            style: TextStyle(color: GoYo.textMuted),
          ),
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
            onPageChanged: (index, _) => setState(() => _current = index),
          ),
          items: widget.highlights.map((hl) {
            final imageUrl =
                widget.resolveImage(hl['image_url'], fallbackSeed: 'highlight');
            return GestureDetector(
              onTap: () =>
                  widget.onTap?.call(Map<String, dynamic>.from(hl as Map)),
              child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.network(
                    imageUrl,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(color: GoYo.navy),
                  ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.center,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            GoYo.navy.withValues(alpha: 0.8),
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
                            color: GoYo.amber, size: 18),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            hl['title'] ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.inter(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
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
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(widget.highlights.length, (index) {
            final active = index == _current;
            return AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: active ? 20 : 7,
              height: 7,
              decoration: BoxDecoration(
                color: active ? GoYo.tealDark : GoYo.line,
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
    final destination = (payload['location'] ??
            payload['stay_location']?['name'] ??
            (name.isNotEmpty ? name : 'Your trip'))
        .toString();

    DateTime? start;
    DateTime? end;
    try {
      final s = payload['start_datetime'] as String?;
      final e = payload['end_datetime'] as String?;
      if (s != null) start = DateTime.parse(s);
      if (e != null) end = DateTime.parse(e);
    } catch (_) {}
    final dates = start == null
        ? ''
        : end == null
            ? _fmt(start)
            : '${_fmt(start)} — ${_fmt(end)}';

    final days = (plan['days'] as List? ?? []);
    final spots = days.fold<int>(
        0, (sum, d) => sum + ((d['items'] as List?)?.length ?? 0));
    final today = DateTime.now();
    final startsToday = start != null &&
        DateTime(start.year, start.month, start.day) ==
            DateTime(today.year, today.month, today.day);
    final started = start != null && start.isBefore(today) && !startsToday;

    return GestureDetector(
      onTap: onView,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: GoYo.line),
          boxShadow: GoYo.softShadow,
        ),
        child: Column(
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: GoYo.teal.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.route_rounded,
                      color: GoYo.tealDark, size: 23),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        destination,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: GoYo.ink,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        [
                          if (days.isNotEmpty)
                            '${days.length} day${days.length == 1 ? '' : 's'}',
                          if (spots > 0) '$spots spots',
                        ].join(' · '),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: GoYo.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: (started || startsToday)
                        ? GoYo.amber.withValues(alpha: 0.18)
                        : GoYo.teal.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    startsToday
                        ? 'Today!'
                        : started
                            ? 'Ongoing'
                            : 'Upcoming',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      // Amber pops on the dark tint; the darker shade is
                      // needed for contrast on the light tint.
                      color: (started || startsToday)
                          ? (GoYo.dark ? GoYo.amber : const Color(0xFFB45309))
                          : GoYo.tealDark,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Container(height: 1, color: GoYo.line),
            const SizedBox(height: 14),
            Row(
              children: [
                Icon(Icons.calendar_month_rounded,
                    size: 17, color: GoYo.textMuted),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    dates,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: GoYo.ink,
                    ),
                  ),
                ),
                FilledButton(
                  onPressed: onView,
                  style: _ctaButtonStyle(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 18, vertical: 10),
                    radius: 12,
                  ),
                  child: const Text(
                    'View itinerary',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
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
    return GestureDetector(
      onTap: onPlan,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: GoYo.line),
          boxShadow: GoYo.softShadow,
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: GoYo.teal.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.add_location_alt_rounded,
                  color: GoYo.tealDark, size: 23),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'No trip on the horizon',
                    style: GoogleFonts.inter(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Build an itinerary and it will show up here.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: GoYo.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: onPlan,
              style: _ctaButtonStyle(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                radius: 12,
              ),
              child: const Text(
                'Plan a trip',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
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
        padding: EdgeInsets.symmetric(horizontal: 20),
        child: Text(
          'No destinations available yet.',
          style: TextStyle(color: GoYo.textMuted),
        ),
      );
    }

    return SizedBox(
      height: 235,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: destinations.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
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
    return GestureDetector(
      onTap: onTap ??
          () {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const ComingSoonPage(featureName: 'Bookings'),
              ),
            );
          },
      child: Container(
        width: 165,
        decoration: BoxDecoration(
          color: GoYo.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: GoYo.line),
          boxShadow: GoYo.softShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                  child: Image.network(
                    imageUrl,
                    height: 120,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      height: 120,
                      color: GoYo.line,
                      child: Icon(Icons.image_rounded, color: GoYo.textMuted),
                    ),
                  ),
                ),
                Positioned(
                  top: 10,
                  right: 10,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(
                      color: GoYo.navy.withValues(alpha: 0.82),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.star_rounded,
                            color: GoYo.amber, size: 13),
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
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    price,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: GoYo.tealDark,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      decoration: BoxDecoration(
                        color: GoYo.teal,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Center(
                        child: Text(
                          // Auto-mode cards are real spots on the map;
                          // manual cards keep the bookings teaser.
                          onTap != null ? 'View spot' : 'Book now',
                          style: const TextStyle(
                            color: GoYo.navy,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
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
