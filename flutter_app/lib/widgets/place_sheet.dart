import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api_config.dart';
import '../app_theme.dart';
import '../models/place_model.dart';
import '../services/app_sync.dart';
import '../services/offline_visit_queue.dart';
import '../services/secure_http.dart' as http;
import 'celebration_overlay.dart';
import 'slide_to_complete.dart';

/// Everything the shared place sheet needs from its host page.
///
/// The Explore page passes its own live state and API methods so the sheet
/// stays perfectly in sync with the map; other hosts (itinerary route map)
/// use [PlaceSheetDeps.standalone], which talks to the same endpoints and
/// keeps completion state in [ProgressSync].
class PlaceSheetDeps {
  final String userEmail;
  final Set<int> savedPlaceIds;
  final Set<int> completedPlaceIds;
  final Map<int, double> userRatings;
  final int Function() userLevel;
  final Future<List<Map<String, dynamic>>> Function(int placeId) fetchPhotos;
  final Future<bool> Function(int placeId) uploadPhoto;
  final Future<PlaceModel?> Function(int placeId, double rating) ratePlace;
  final Future<Map<String, dynamic>?> Function(PlaceModel place) claimVisit;
  final Future<void> Function(int placeId, bool shouldUnsave) toggleSave;
  final void Function(String message) showSnack;

  /// Fired when the sheet mutates shared state (save toggle, completion) so
  /// the host page can rebuild its markers.
  final VoidCallback? onChanged;

  PlaceSheetDeps({
    required this.userEmail,
    required this.savedPlaceIds,
    required this.completedPlaceIds,
    required this.userRatings,
    required this.userLevel,
    required this.fetchPhotos,
    required this.uploadPhoto,
    required this.ratePlace,
    required this.claimVisit,
    required this.toggleSave,
    required this.showSnack,
    this.onChanged,
  });

  /// Self-contained deps for hosts outside the Explore page. Uses the same
  /// backend endpoints and completion rules (server-side GPS verification).
  factory PlaceSheetDeps.standalone({
    required BuildContext context,
    required String userEmail,
    required Set<int> savedPlaceIds,
    required Map<int, double> userRatings,
    VoidCallback? onChanged,
  }) {
    void snack(String m) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(SnackBar(content: Text(m)));
    }

    return PlaceSheetDeps(
      userEmail: userEmail,
      savedPlaceIds: savedPlaceIds,
      completedPlaceIds: ProgressSync.instance.completedPlaceIds,
      userRatings: userRatings,
      userLevel: () => ProgressSync.instance.level,
      showSnack: snack,
      onChanged: onChanged,
      fetchPhotos: (placeId) async {
        try {
          final res = await http.get(
            Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos'),
          );
          if (res.statusCode == 200) {
            return (json.decode(res.body) as List).cast<Map<String, dynamic>>();
          }
        } catch (_) {}
        return [];
      },
      uploadPhoto: (placeId) async {
        try {
          final picked = await ImagePicker().pickImage(
            source: ImageSource.gallery,
            maxWidth: 1600,
            imageQuality: 85,
          );
          if (picked == null) return false;
          final request =
              http.MultipartRequest(
                  'POST',
                  Uri.parse(
                    '${ApiConfig.baseUrl}/api/app/places/$placeId/photos',
                  ),
                )
                ..fields['user_email'] = userEmail
                ..files.add(
                  await http.MultipartFile.fromPath('file', picked.path),
                );
          final response = await http.pinnedClient.send(request);
          if (response.statusCode == 200) {
            snack('Photo added!');
            return true;
          }
          final body = json.decode(await response.stream.bytesToString());
          snack(body['detail'] ?? 'Could not upload photo');
        } catch (_) {
          snack('Photo upload failed');
        }
        return false;
      },
      ratePlace: (placeId, rating) async {
        if (userEmail.isEmpty) {
          snack('Sign in to rate places');
          return null;
        }
        try {
          final res = await http.post(
            Uri.parse(
              '${ApiConfig.baseUrl}/api/app/places/$placeId/rate'
              '?rating=$rating&user_email=${Uri.encodeQueryComponent(userEmail)}',
            ),
          );
          if (res.statusCode == 200) {
            userRatings[placeId] = rating;
            return PlaceModel.fromJson(json.decode(res.body));
          }
        } catch (_) {}
        return null;
      },
      claimVisit: (place) async {
        if (userEmail.isEmpty) {
          snack('Sign in to complete spots');
          return null;
        }
        Position pos;
        try {
          if (!await Geolocator.isLocationServiceEnabled()) {
            snack('Turn on location services to complete spots');
            return null;
          }
          var permission = await Geolocator.checkPermission();
          if (permission == LocationPermission.denied) {
            permission = await Geolocator.requestPermission();
          }
          if (permission == LocationPermission.denied ||
              permission == LocationPermission.deniedForever) {
            snack('Location permission is needed to verify your visit');
            return null;
          }
          pos = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: Duration(seconds: 12),
            ),
          );
        } catch (_) {
          snack('Could not get a GPS fix — try again outdoors');
          return null;
        }
        try {
          final res = await http.post(
            Uri.parse('${ApiConfig.baseUrl}/api/app/places/${place.id}/visit'),
            headers: {'Content-Type': 'application/json'},
            body: json.encode({
              'user_email': userEmail,
              'lat': pos.latitude,
              'lon': pos.longitude,
              'accuracy_m': pos.accuracy,
            }),
          );
          final data = json.decode(res.body);
          if (res.statusCode == 200) {
            ProgressSync.instance.apply(data);
            onChanged?.call();
            return data;
          }
          final detail = (data['detail'] ?? '') as String;
          if (detail.contains('get within')) {
            // Too far from the spot: popup instead of a snack, so the
            // "stand within 150 meters" rule is unmissable.
            if (context.mounted) {
              await showStandCloserPopup(
                context,
                distanceLine: '${detail.split(' — ').first}.',
              );
            }
          } else {
            snack(detail.isNotEmpty ? detail : 'Could not complete this spot');
          }
          return null;
        } catch (_) {
          // No network (hill top, dead zone): store-and-forward. GPS came
          // from satellites, the geofence is the cached place — evaluate
          // locally, queue the timestamped claim, sync when back online.
          final offline = await OfflineVisitQueue.instance.handleOffline(
              place: place, email: userEmail, pos: pos);
          final status = offline['status'];
          if (status == 'queued_offline') {
            onChanged?.call();
            return offline; // sheet shows the offline confirmation
          }
          if (status == 'too_far' && context.mounted) {
            await showStandCloserPopup(
              context,
              distanceLine: 'You are ${offline['distance_m']} m away.',
            );
          } else if (status == 'weak_gps') {
            snack('GPS signal too weak — move to open sky and retry');
          }
          return null;
        }
      },
      toggleSave: (placeId, shouldUnsave) async {
        if (userEmail.isEmpty) return;
        try {
          final url =
              '${ApiConfig.baseUrl}/api/app/users/$userEmail/saved-places/$placeId';
          final res = shouldUnsave
              ? await http.delete(Uri.parse(url))
              : await http.post(Uri.parse(url));
          if (res.statusCode == 200) SavedSpotsSync.instance.bump();
        } catch (_) {}
      },
    );
  }
}

void _sharePlace(PlaceSheetDeps deps, PlaceModel place) {
  final link =
      'https://www.google.com/maps/search/?api=1&query=${place.latitude},${place.longitude}';
  Clipboard.setData(
    ClipboardData(
      text: 'I just completed "${place.placeName}" on GoYo! 🏆 $link',
    ),
  );
  deps.showSnack('Share message copied to clipboard');
}

Future<void> _launchMaps(double latitude, double longitude) async {
  final Uri url = Uri.parse(
    'https://www.google.com/maps/search/?api=1&query=$latitude,$longitude',
  );
  try {
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } else {
      await launchUrl(url);
    }
  } catch (e) {
    debugPrint("Error launching maps: $e");
  }
}

/// THE spot popup: the game-card place sheet used by the Explore map and
/// the itinerary route map — image header, XP badge, save bookmark, rating,
/// slide-to-complete (server-verified), photos, share and navigate.
void showPlaceSheet(
  BuildContext context,
  PlaceModel place,
  PlaceSheetDeps deps,
) {
  double avgRating = place.rating;
  int numRatings = place.numRatings;
  final int xp = (place.categories ?? [])
      .fold<int>(0, (m, c) => c.points > m ? c.points : m)
      .clamp(0, 1 << 31);
  final int placeXp = xp == 0 ? 10 : xp;

  List<Map<String, dynamic>> photos = [];
  bool photosLoaded = false;
  bool claiming = false;

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final isSaved = deps.savedPlaceIds.contains(place.id);
        final isCompleted = deps.completedPlaceIds.contains(place.id);
        final myRating = deps.userRatings[place.id] ?? 0;
        final myPhotoCount = photos
            .where((p) => p['user_email'] == deps.userEmail)
            .length;

        if (!photosLoaded) {
          photosLoaded = true;
          deps.fetchPhotos(place.id).then((list) {
            if (ctx.mounted) setSheetState(() => photos = list);
          });
        }

        // DraggableScrollableSheet, not a bare SingleChildScrollView inside a
        // height-capped Container. The old arrangement worked only while the
        // content was short enough not to scroll: once it overflowed — a long
        // description like The Real Mary King's Close at 501 characters — the
        // inner scroll view won every downward drag and the sheet could not be
        // pulled closed. Handing the sheet's own controller to the scroll view
        // is what lets the two share the gesture: scroll while there is more
        // to see, drag the sheet once it is back at the top.
        return DraggableScrollableSheet(
          initialChildSize: 0.72,
          minChildSize: 0.4,
          maxChildSize: 0.94,
          expand: false,
          snap: true,
          snapSizes: const [0.72],
          builder: (ctx, sheetScrollController) => Container(
          decoration: BoxDecoration(
            color: GoYo.card,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
            border: Border.all(
              color: isCompleted
                  ? GoYo.teal.withValues(alpha: 0.6)
                  : GoYo.line.withValues(alpha: 0.5),
              width: 1.2,
            ),
          ),
          child: SingleChildScrollView(
            controller: sheetScrollController,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 30),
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
                // ── Game-card header: image + gradient + XP / status badges
                Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: AspectRatio(
                        aspectRatio: 1.5,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            place.imageUrl != null && place.imageUrl!.isNotEmpty
                                ? Image.network(
                                    '${ApiConfig.baseUrl}${place.imageUrl}',
                                    fit: BoxFit.cover,
                                    loadingBuilder: (context, child, progress) {
                                      if (progress == null) return child;
                                      return Container(
                                        color: GoYo.bg,
                                        child: const Center(
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: GoYo.tealDark,
                                          ),
                                        ),
                                      );
                                    },
                                    errorBuilder: (ctx, err, stack) =>
                                        Container(
                                          color: GoYo.bg,
                                          child: Center(
                                            child: Icon(
                                              Icons
                                                  .image_not_supported_outlined,
                                              size: 44,
                                              color: GoYo.textMuted,
                                            ),
                                          ),
                                        ),
                                  )
                                : Container(
                                    color: GoYo.bg,
                                    child: Center(
                                      child: Icon(
                                        Icons.landscape_rounded,
                                        size: 44,
                                        color: GoYo.textMuted,
                                      ),
                                    ),
                                  ),
                            // Cinematic bottom gradient
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    stops: const [0.45, 1.0],
                                    colors: [
                                      Colors.transparent,
                                      Colors.black.withValues(alpha: 0.65),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            // Title over the image, game-card style
                            Positioned(
                              left: 14,
                              right: 14,
                              bottom: 12,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (place.isPending)
                                    Container(
                                      margin: const EdgeInsets.only(bottom: 6),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 9,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: GoYo.amber,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.hourglass_top_rounded,
                                            size: 12,
                                            color: Colors.white,
                                          ),
                                          SizedBox(width: 4),
                                          Text(
                                            'Pending admin review',
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w900,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  // Entry cost badge — Free or Paid.
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 6),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: place.isPaid
                                          ? GoYo.amber
                                          : const Color(0xFF16A34A),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          place.isPaid
                                              ? Icons.payments_rounded
                                              : Icons.money_off_rounded,
                                          size: 12,
                                          color: Colors.white,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          place.isPaid ? 'Paid' : 'Free',
                                          style: const TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w900,
                                            color: Colors.white,
                                            letterSpacing: 0.3,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    place.placeName,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.inter(
                                      fontSize: 21,
                                      fontWeight: FontWeight.w900,
                                      color: Colors.white,
                                      letterSpacing: -0.4,
                                      shadows: const [
                                        Shadow(
                                          color: Colors.black54,
                                          blurRadius: 8,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // XP reward / completed badge
                    Positioned(
                      top: 12,
                      left: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: isCompleted
                                ? [GoYo.teal, GoYo.tealDark]
                                : [
                                    const Color(0xFF7B5CFF),
                                    const Color(0xFF5636D6),
                                  ],
                          ),
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.3),
                              blurRadius: 8,
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isCompleted
                                  ? Icons.check_circle_rounded
                                  : Icons.bolt_rounded,
                              color: Colors.white,
                              size: 16,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              isCompleted ? 'COMPLETED' : '+$placeXp XP',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Save bookmark
                    Positioned(
                      top: 12,
                      right: 12,
                      child: GestureDetector(
                        onTap: () {
                          final nextSaved = !isSaved;
                          if (nextSaved) {
                            deps.savedPlaceIds.add(place.id);
                          } else {
                            deps.savedPlaceIds.remove(place.id);
                          }
                          deps.onChanged?.call();
                          setSheetState(() {});
                          deps.toggleSave(place.id, !nextSaved);
                        },
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: isSaved ? GoYo.teal : GoYo.card,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.2),
                                blurRadius: 8,
                              ),
                            ],
                          ),
                          child: Icon(
                            isSaved
                                ? Icons.bookmark_rounded
                                : Icons.bookmark_outline_rounded,
                            color: GoYo.ink,
                            size: 21,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                // ── Category chips + read-only rating
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: (place.categories ?? []).map((c) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: GoYo.teal.withValues(alpha: 0.13),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              c.name,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: GoYo.tealDark,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // Rating is display-only here; rating happens after completing.
                Row(
                  children: [
                    Text(
                      avgRating.toStringAsFixed(1),
                      style: GoogleFonts.inter(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: GoYo.ink,
                      ),
                    ),
                    const SizedBox(width: 8),
                    ...List.generate(5, (index) {
                      final starValue = index + 1;
                      final IconData icon = avgRating >= starValue - 0.25
                          ? Icons.star_rounded
                          : avgRating >= starValue - 0.75
                          ? Icons.star_half_rounded
                          : Icons.star_outline_rounded;
                      return Icon(icon, color: GoYo.amber, size: 22);
                    }),
                    const SizedBox(width: 8),
                    Text(
                      '($numRatings)',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: GoYo.textMuted,
                      ),
                    ),
                  ],
                ),
                // ── Opening hours (hidden when the admin left them blank)
                if (place.hoursLabel != null) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(
                        place.is24Hours
                            ? Icons.access_time_filled_rounded
                            : Icons.schedule_rounded,
                        size: 17,
                        color: GoYo.tealDark,
                      ),
                      const SizedBox(width: 7),
                      Text(
                        place.hoursLabel!,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: GoYo.ink,
                        ),
                      ),
                    ],
                  ),
                ],
                if (place.description != null &&
                    place.description!.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _Description(text: place.description!),
                ],
                const SizedBox(height: 18),
                // ── The task: long slide-to-complete bar with a compact
                //    round Navigate button beside it.
                if (!isCompleted) ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        // Completion (and its XP) is account-bound: guests
                        // get a disabled slider and a sign-in hint on tap.
                        child: GestureDetector(
                          onTap: deps.userEmail.isEmpty
                              ? () => deps.showSnack(
                                  'Sign in to complete spots and earn XP',
                                )
                              : null,
                          child: SlideToComplete(
                            label: deps.userEmail.isEmpty
                                ? 'SIGN IN TO COMPLETE'
                                : 'SLIDE TO COMPLETE',
                            enabled: deps.userEmail.isNotEmpty,
                            busy: claiming,
                            trackColor: GoYo.navy,
                            thumbColor: GoYo.teal,
                            onCompleted: () async {
                              setSheetState(() => claiming = true);
                              final prevLevel = deps.userLevel();
                              final result = await deps.claimVisit(place);
                              if (!ctx.mounted) return false;
                              setSheetState(() => claiming = false);
                              if (result == null) return false;
                              if (result['status'] == 'queued_offline') {
                                // Verified offline against the cached
                                // geofence with satellite GPS; XP arrives
                                // when the queued claim syncs.
                                setSheetState(() {});
                                deps.showSnack(
                                    'Spot completed offline! Your XP will '
                                    'be added when you\'re back online.');
                                return true;
                              }
                              final newLevel =
                                  (result['level'] ?? prevLevel) as int;
                              setSheetState(() {});
                              await CelebrationOverlay.show(
                                ctx,
                                points: result['points_awarded'] ?? 0,
                                level: newLevel,
                                leveledUp: newLevel > prevLevel,
                                placeName: place.placeName,
                              );
                              return true;
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      // Small round navigate button
                      Tooltip(
                        message: 'Navigate',
                        child: GestureDetector(
                          onTap: () {
                            Navigator.pop(ctx);
                            deps.showSnack('Opening Google Maps…');
                            _launchMaps(place.latitude, place.longitude);
                          },
                          child: Container(
                            width: 58,
                            height: 58,
                            decoration: BoxDecoration(
                              color: GoYo.teal,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.22),
                                  blurRadius: 8,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.navigation_rounded,
                              color: GoYo.navy,
                              size: 24,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: Text(
                      'Get within ${(place.categories ?? []).any((c) => const {'Mountain', 'Beach', 'Waterfall', 'Campsite'}.contains(c.name)) ? 200 : 150} m of this spot to complete it',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: GoYo.textMuted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ] else ...[
                  // ── Mission complete: rate, add photos, share
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: GoYo.teal.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: GoYo.teal.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: const [
                            Icon(
                              Icons.emoji_events_rounded,
                              color: GoYo.amber,
                              size: 20,
                            ),
                            SizedBox(width: 6),
                            Text(
                              'Spot completed — nice one!',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: GoYo.tealDark,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Text(
                              myRating > 0 ? 'Your rating:' : 'Rate it:',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: GoYo.textMuted,
                              ),
                            ),
                            const SizedBox(width: 8),
                            ...List.generate(5, (index) {
                              final starValue = index + 1;
                              return GestureDetector(
                                onTap: () async {
                                  final updated = await deps.ratePlace(
                                    place.id,
                                    starValue.toDouble(),
                                  );
                                  if (updated != null && ctx.mounted) {
                                    setSheetState(() {
                                      avgRating = updated.rating;
                                      numRatings = updated.numRatings;
                                    });
                                  }
                                },
                                child: Icon(
                                  starValue <= myRating
                                      ? Icons.star_rounded
                                      : Icons.star_outline_rounded,
                                  color: GoYo.amber,
                                  size: 26,
                                ),
                              );
                            }),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: myPhotoCount >= 3
                                    ? null
                                    : () async {
                                        final ok = await deps.uploadPhoto(
                                          place.id,
                                        );
                                        if (ok && ctx.mounted) {
                                          final list = await deps.fetchPhotos(
                                            place.id,
                                          );
                                          if (ctx.mounted) {
                                            setSheetState(() => photos = list);
                                          }
                                        }
                                      },
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: GoYo.tealDark,
                                  side: BorderSide(
                                    color: GoYo.teal.withValues(alpha: 0.6),
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                icon: const Icon(
                                  Icons.add_a_photo_rounded,
                                  size: 17,
                                ),
                                label: Text(
                                  'Photo ($myPhotoCount/3)',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _sharePlace(deps, place),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: GoYo.tealDark,
                                  side: BorderSide(
                                    color: GoYo.teal.withValues(alpha: 0.6),
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                icon: const Icon(Icons.share_rounded, size: 17),
                                label: const Text(
                                  'Share',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            // Small round navigate button
                            Tooltip(
                              message: 'Navigate',
                              child: GestureDetector(
                                onTap: () {
                                  Navigator.pop(ctx);
                                  deps.showSnack('Opening Google Maps…');
                                  _launchMaps(place.latitude, place.longitude);
                                },
                                child: Container(
                                  width: 40,
                                  height: 40,
                                  decoration: const BoxDecoration(
                                    color: GoYo.teal,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.navigation_rounded,
                                    color: GoYo.navy,
                                    size: 19,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
                // ── Traveler photo wall
                if (photos.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Text(
                    'Traveler photos',
                    style: GoogleFonts.inter(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      color: GoYo.ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 86,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: photos.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (_, i) => ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.network(
                          '${ApiConfig.baseUrl}${photos[i]['image_url']}',
                          width: 86,
                          height: 86,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(
                            width: 86,
                            color: GoYo.bg,
                            child: Icon(
                              Icons.broken_image_outlined,
                              color: GoYo.textMuted,
                              size: 22,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          ),
        );
      },
    ),
  );
}

/// A place description that starts folded.
///
/// Long entries — The Real Mary King's Close runs to 501 characters — pushed
/// everything below them off the first screenful, so the slide-to-complete bar
/// and the Navigate button were only reachable by scrolling past a wall of
/// prose. Four lines is enough to tell whether the rest is worth reading.
///
/// The toggle is only drawn when the text actually overflows: a "Read more"
/// under three lines that expands to three lines is a lie about there being
/// more, and a control that does nothing is worse than no control.
class _Description extends StatefulWidget {
  final String text;
  const _Description({required this.text});

  @override
  State<_Description> createState() => _DescriptionState();
}

class _DescriptionState extends State<_Description> {
  static const _collapsedLines = 4;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 14, color: GoYo.textMuted, height: 1.5);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Lay the text out at the real width to find out whether it overflows,
        // rather than guessing from a character count — the same string wraps
        // differently on a narrow phone and a tablet.
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: _collapsedLines,
          textDirection: Directionality.of(context),
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: Text(
                widget.text,
                style: style,
                maxLines: _expanded ? null : _collapsedLines,
                overflow: _expanded
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
              ),
            ),
            if (overflows)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  // Generous vertical padding: the tap target has to clear
                  // 44px even though the label itself is small.
                  padding: const EdgeInsets.only(top: 8, bottom: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _expanded ? 'Read less' : 'Read more',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: GoYo.tealDark,
                        ),
                      ),
                      const SizedBox(width: 2),
                      AnimatedRotation(
                        turns: _expanded ? 0.5 : 0,
                        duration: const Duration(milliseconds: 220),
                        child: Icon(Icons.keyboard_arrow_down_rounded,
                            size: 18, color: GoYo.tealDark),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
