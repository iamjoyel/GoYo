import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../services/map_chooser.dart';

import '../api_config.dart';
import '../app_theme.dart';
import '../models/photo_report_reason.dart';
import '../models/place_hours.dart';
import '../models/place_model.dart';
import '../models/trailhead.dart';
import '../services/api_cache.dart';
import '../services/app_sync.dart';
import '../services/offline_visit_queue.dart';
import '../services/saved_spots_store.dart';
import '../services/secure_http.dart' as http;
import '../services/share_links.dart';
import '../services/trailheads_source.dart';
import '../services/visit_photos.dart';
import '../photo_report_page.dart';
import '../trailhead_map_page.dart';
import 'action_popover.dart';
import 'category_illustration.dart';
import 'celebration_overlay.dart';
import 'photo_viewer.dart';
import 'place_image.dart';
import 'slide_to_complete.dart';
import 'soft.dart';
import 'trailhead_section.dart';
import 'weekly_hours_popover.dart';
import '../services/json_body.dart';
import '../services/location_access.dart';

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
  /// The spot's visit photos, or null when they could not be loaded: the
  /// sheet then keeps what it shows rather than showing none.
  final Future<List<Map<String, dynamic>>?> Function(int placeId) fetchPhotos;
  final Future<bool> Function(int placeId) uploadPhoto;

  /// Add as many photos at once as [slotsLeft] allows, each checked on the
  /// phone first ([addVisitPhotos]). Null keeps the one-at-a-time
  /// [uploadPhoto] (tests that never press the button pass none).
  final Future<bool> Function(BuildContext context, int placeId, int slotsLeft)?
      uploadPhotos;

  /// Take the traveller to the page someone else's visit photo is reported
  /// on, with [reason] already chosen there; [PhotoReportPage] unless a host
  /// passes its own (tests do).
  ///
  /// True means a case was opened -- the page sends, not this, and the
  /// receipt it hands back on the way out is the only evidence of one. False
  /// covers both "they left without sending" and "the send failed", which
  /// the page has already said in its own words.
  ///
  /// No caller reads that answer today: the viewer awaits this only to clear
  /// an invisible busy flag (photo_viewer.dart:388) and marks nothing as
  /// reported. It is typed and documented all the same because this contract
  /// is the hosts' as much as ours, and because the fact is real at the
  /// moment it is known -- see `_openConversation`
  /// (photo_report_page.dart:423) for the one path where answering it
  /// honestly needed work.
  final Future<bool> Function(BuildContext context, PlaceModel place,
      ViewerPhoto photo, PhotoReportReason reason) reportPhoto;

  /// Put a new file in place of one of the traveller's own visit photos
  /// (the new image path, or null when nothing was replaced), or delete one
  /// (true once the server said yes). [replaceVisitPhoto] and
  /// [deleteVisitPhoto] unless a host passes its own (tests do).
  final Future<String?> Function(int placeId, int photoId) replacePhoto;
  final Future<bool> Function(int placeId, int photoId) deletePhoto;
  final Future<PlaceModel?> Function(int placeId, double rating) ratePlace;
  final Future<Map<String, dynamic>?> Function(PlaceModel place) claimVisit;
  final Future<void> Function(int placeId, bool shouldUnsave) toggleSave;
  final void Function(String message) showSnack;

  /// Fired when the sheet mutates shared state (save toggle, completion) so
  /// the host page can rebuild its markers.
  final VoidCallback? onChanged;

  /// The spot's week of opening hours, or null when it could not be loaded.
  /// Every host gets [fetchWeekHours] unless it passes its own (tests do).
  final Future<WeekHours?> Function(int placeId) fetchHours;

  /// The spot's trailheads, or null when they could not be loaded. Asked
  /// for only when the spot has them switched on; [fetchTrailheadsFor]
  /// unless a host passes its own (tests do).
  final Future<List<Trailhead>?> Function(int placeId) fetchTrailheads;

  /// How Navigate finds the installed maps apps; map_launcher unless a test
  /// passes its own.
  final MapDiscovery? discoverMaps;

  /// A completed spot's public link; [fetchShareLink] unless a test passes
  /// its own.
  final Future<ShareLinkResult> Function(int placeId) shareLink;

  /// Opens the native share sheet with [text], unfolding from [origin] on
  /// iPad; share_plus unless a test passes its own.
  final Future<void> Function(String text, Rect? origin) shareText;

  PlaceSheetDeps({
    this.discoverMaps,
    Future<WeekHours?> Function(int placeId)? fetchHours,
    Future<List<Trailhead>?> Function(int placeId)? fetchTrailheads,
    Future<ShareLinkResult> Function(int placeId)? shareLink,
    Future<void> Function(String text, Rect? origin)? shareText,
    Future<String?> Function(int placeId, int photoId)? replacePhoto,
    Future<bool> Function(int placeId, int photoId)? deletePhoto,
    Future<bool> Function(BuildContext context, PlaceModel place,
            ViewerPhoto photo, PhotoReportReason reason)?
        reportPhoto,
    this.uploadPhotos,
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
  })  : fetchHours = fetchHours ?? fetchWeekHours,
        fetchTrailheads = fetchTrailheads ?? fetchTrailheadsFor,
        shareLink = shareLink ?? fetchShareLink,
        shareText = shareText ?? _systemShare,
        replacePhoto = replacePhoto ??
            ((placeId, photoId) =>
                replaceVisitPhoto(placeId, photoId, showSnack)),
        deletePhoto = deletePhoto ??
            ((placeId, photoId) =>
                deleteVisitPhoto(placeId, photoId, showSnack)),
        reportPhoto = reportPhoto ??
            // The page sends; this only takes the traveller there and reads
            // whether a receipt came back with them. `photo.id` is unwrapped
            // here because the viewer offers Report on nothing else
            // (photo_viewer.dart:528), and a path that is not a string is
            // the empty one [PlaceImage] already draws its fallback tile
            // for -- neither is worth refusing a report over.
            ((context, place, photo, reason) async =>
                await Navigator.of(context)
                    .push(MaterialPageRoute<PhotoReportReceipt>(
                      builder: (_) => PhotoReportPage(
                        placeId: place.id,
                        photoId: photo.id!,
                        placeName: place.placeName,
                        photoPath: photo.path is String ? photo.path : '',
                        reason: reason,
                      ),
                    )) !=
                null);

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
      // Most of these land after an await (a save's refusal among them),
      // by when the host may be gone: looking up a gone page's ancestors
      // throws in a debug build.
      if (!context.mounted) return;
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
      fetchPhotos: fetchVisitPhotos,
      uploadPhoto: (placeId) => addVisitPhoto(placeId, userEmail, snack),
      uploadPhotos: (c, placeId, slotsLeft) =>
          addVisitPhotos(c, placeId, slotsLeft, userEmail, snack),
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
        // requireFine, for the reason spelled out in LocationDenial: an
        // Approximate grant passes every permission check and then fails the
        // 150 m geofence, and the traveller was told to move to open sky.
        final located = await getLocation(
            timeLimit: const Duration(seconds: 12), requireFine: true);
        if (!located.ok) {
          snack(located.message);
          return null;
        }
        final pos = located.position!;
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
          // Status first, then decode, and decode defensively. Decoding an
          // HTML 500 page threw a FormatException that the catch below read as
          // "no network", so the spot was queued offline and ticked -- then
          // un-ticked on the next sync when the server repeated its rejection.
          // See _decodeOrNull in explore_page.dart for the same fix there.
          if (res.statusCode == 200) {
            final data = decodeJsonMap(res.body);
            if (data == null) {
              snack('Could not complete this spot');
              return null;
            }
            ProgressSync.instance.apply(data);
            onChanged?.call();
            return data;
          }
          final detail = detailFrom(res.body);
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
      // Through the store, for a guest too: it shows the change on every
      // page and takes it back if the server refuses. This returned at once
      // for a guest, whose bookmark filled and whose save went nowhere, and
      // otherwise sent its own POST or DELETE and ignored a non-200 or a
      // throw, so a refused change kept a state the server never took.
      toggleSave: (placeId, shouldUnsave) async {
        final store = SavedSpotsStore.instance;
        final outcome = shouldUnsave
            ? await store.unsave(placeId)
            : await store.save(placeId);
        // Saved and the route map hand in a set of their own, not a mirror
        // of the store, so it is put right here, refused or not: the sheet
        // and the host redraw from it.
        if (store.ids.contains(placeId)) {
          savedPlaceIds.add(placeId);
        } else {
          savedPlaceIds.remove(placeId);
        }
        onChanged?.call();
        if (!outcome.ok) {
          snack(shouldUnsave
              ? "Couldn't remove that spot. Try again."
              : "Couldn't save that spot. Try again.");
        }
      },
    );
  }
}

Future<void> _systemShare(String text, Rect? origin) =>
    SharePlus.instance.share(ShareParams(text: text, sharePositionOrigin: origin));

/// Share a completed spot: its goyonders.com link through the native share
/// sheet. The server mints the link only for an account it holds a visit
/// for, so a completion still queued offline is told to wait for the sync.
Future<void> _sharePlace(
    PlaceSheetDeps deps, PlaceModel place, Rect? origin) async {
  switch (await deps.shareLink(place.id)) {
    case ShareLinkOk(:final url):
      try {
        await deps.shareText(
            'I visited ${place.placeName} on GoYo 🏆 $url', origin);
      } catch (_) {
        deps.showSnack("Couldn't open sharing. Try again.");
      }
    case ShareLinkSignedOut():
      deps.showSnack('Sign in again to share this spot.');
    case ShareLinkNotVisited():
      deps.showSnack("Your visit is still syncing. Try again once you're online.");
    case ShareLinkUnavailable():
      deps.showSnack("This spot can't be shared right now.");
    case ShareLinkOffline():
      deps.showSnack("You're offline. Try sharing again once you're connected.");
  }
}

/// The on-screen rect of [key]'s widget, for the iPad share popover's arrow.
Rect? _originOf(GlobalKey key) {
  final box = key.currentContext?.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// Hand the spot to the maps app the traveller picks.
Future<void> _navigateTo(BuildContext ctx, PlaceSheetDeps deps,
        PlaceModel place, GlobalKey anchorKey) =>
    _navigateToPoint(ctx, deps, place.latitude, place.longitude,
        place.placeName, anchorKey);

/// Hand the coordinate to the maps app the traveller picks: the spot, or a
/// trailhead.
///
/// The sheet stays open while the apps are offered and closes only once one
/// is chosen, so a cancel leaves the traveller on the card they were reading.
///
/// Both navigate buttons announced "Opening Google Maps…" and then threw the
/// result away, so a hand-off that failed looked exactly like one that worked.
/// The snack now has to be told whether it was telling the truth.
Future<void> _navigateToPoint(BuildContext ctx, PlaceSheetDeps deps,
    double latitude, double longitude, String title, GlobalKey anchorKey) async {
  final result = await chooseAndNavigate(
    ctx,
    latitude,
    longitude,
    title: title,
    anchorKey: anchorKey,
    discover: deps.discoverMaps,
    onChosen: (app) {
      if (ctx.mounted) Navigator.pop(ctx);
      deps.showSnack('Opening $app…');
    },
  );
  if (result is MapFailed) deps.showSnack('Could not open Maps');
}

/// How much of a screen [screenHeight] tall the spot sheet opens to.
///
/// It opened at a flat 0.72. On a 411 x 914 dp phone that is 658 dp, which
/// holds the photo, the facts, four folded lines of description and the
/// slide-to-complete bar with Navigate beside it. The same fraction of a
/// 640 dp screen is 461 dp, and those actions fell off the bottom (QA A-13) --
/// the content had not shrunk with the screen. It now opens on what the
/// content needs, up to the sheet's existing maximum: 0.72 on a tall phone,
/// 0.94 on a short one.
double spotSheetInitialSize(double screenHeight) {
  if (screenHeight <= 0) return 0.72;
  // What a tall phone gives it today, and what the content has always needed.
  const needed = 0.72 * 914.3;
  return (needed / screenHeight).clamp(0.72, 0.94);
}

/// A spot's week of opening hours from GET /api/app/places/{id}/hours, held
/// in memory for the session so reopening a spot shows its week at once.
/// Not persisted: that would leave a prefs entry for every spot ever opened,
/// and on Android every prefs write rewrites the whole file. Null for any
/// failure: the card then keeps its usual-hours line.
Future<WeekHours?> fetchWeekHours(int placeId) async {
  final body = await ApiCache.instance.get(
    Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/hours'),
    ttl: const Duration(hours: 1),
  );
  return body == null ? null : WeekHours.tryParse(body);
}

/// The spot card's hours line: today's hours once the week is in, the usual
/// hours until then (or if it never comes), and nothing when neither says
/// anything.
String? spotHoursLine(PlaceModel place, WeekHours? week, DateTime now) {
  if (week != null && week.anyListed) return week.todayLabel(now);
  return place.hoursLabel;
}

/// Whether the hours line offers the week. Not when the week came back with
/// nothing listed: a spot with only an opening time ("Opens 09:00") resolves
/// to seven unlisted days, and a tap would contradict the line it came from.
bool spotHoursOpenWeek(WeekHours? week) => week == null || week.anyListed;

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
  // Whether a load has ever answered: until then the traveller's count is
  // unknown, not zero.
  bool photosKnown = false;
  // The photo a replace or delete is under way for; its tile says so.
  int? busyPhotoId;
  // Photos being picked, checked and uploaded: the Photo button waits, so a
  // second tap cannot open a second picker.
  bool addingPhotos = false;
  // Each photo's tile: what the traveller's own unfold their popover from,
  // and what every photo grows out of when it opens full screen.
  final photoKeys = <int, GlobalKey>{};
  final headerPhotoKey = GlobalKey();
  bool claiming = false;
  // The week of hours, asked for once as the sheet opens so the line below
  // can say today's hours and the popover opens with the days already in.
  WeekHours? week;
  bool hoursRequested = false;
  final hoursKey = GlobalKey();
  // The spot's trailheads, asked for once and only when switched on. Null
  // until they arrive, and for good if the load fails: no card, no error.
  List<Trailhead>? trailheads;
  bool trailheadsRequested = false;
  int? selectedTrailheadId;
  // What the maps chooser unfolds from: whichever Navigate was pressed.
  final navigateKey = GlobalKey();
  final trailheadNavigateKey = GlobalKey();
  // Share asks the server for the link first: busy until it answers, so a
  // second tap cannot mint (or open the share sheet) twice.
  bool sharing = false;
  final shareKey = GlobalKey();

  // Worked out once, not per rebuild: DraggableScrollableSheet compares its
  // snap sizes by identity and re-snaps whenever the list is a new one.
  final openAt = spotSheetInitialSize(MediaQuery.sizeOf(context).height);
  final snapSizes = [openAt];

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    // Rebuilt whenever the saved spots change, not only on its own taps. A
    // modal route is not rebuilt by its host's setState, so when the server
    // refused a save, the card behind and the store went back to unsaved
    // while this bookmark stayed filled; a second tap then sent an unsave
    // the store ignored, and the save the traveller meant was lost. Here
    // for every host: the rebuild lands on the next frame, by when
    // Explore's own listener has re-synced its mirror and the standalone
    // deps have put their set right after the reply.
    builder: (ctx) => ListenableBuilder(
      listenable: SavedSpotsStore.instance,
      builder: (ctx, _) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final isSaved = deps.savedPlaceIds.contains(place.id);
        final isCompleted = deps.completedPlaceIds.contains(place.id);
        final myRating = deps.userRatings[place.id] ?? 0;
        final myPhotoCount = photos
            .where((p) => isOwnVisitPhoto(p, deps.userEmail))
            .length;

        // A load that fails keeps the wall as it is: a failure is not "no
        // photos", and a replace that failed must leave the old one showing.
        Future<void> refreshPhotos() async {
          final list = await deps.fetchPhotos(place.id);
          if (list != null && ctx.mounted) {
            setSheetState(() {
              photos = list;
              photosKnown = true;
            });
          }
        }

        // Answers the new path, so the full-screen viewer can show it too.
        Future<String?> replaceOne(int id) async {
          setSheetState(() => busyPhotoId = id);
          final url = await deps.replacePhoto(place.id, id);
          if (!ctx.mounted) return null;
          setSheetState(() {
            busyPhotoId = null;
            // Shown at once: the old file is already being deleted, so a
            // reload that fails must not leave it on the wall.
            if (url != null && url.isNotEmpty) {
              photos = [
                for (final p in photos)
                  p['id'] == id ? {...p, 'image_url': url} : p,
              ];
            }
          });
          // Asked again whatever the answer: a replace that timed out on the
          // way back may still have landed.
          await refreshPhotos();
          return url;
        }

        Future<bool> deleteOne(int id) async {
          setSheetState(() => busyPhotoId = id);
          final ok = await deps.deletePhoto(place.id, id);
          if (!ctx.mounted) return ok;
          setSheetState(() {
            busyPhotoId = null;
            if (ok) photos = [...photos.where((p) => p['id'] != id)];
          });
          // Either way: a 404 means another device already deleted it.
          await refreshPhotos();
          return ok;
        }

        // Every traveller's photo opens full screen for anyone who can see
        // the spot; the list is the one the card already holds, so what the
        // viewer shows is exactly what the server let this caller see.
        void openPhoto(int index) => PhotoViewer.show(
              ctx,
              initialIndex: index,
              photos: [
                for (final p in photos)
                  ViewerPhoto(
                    path: p['image_url'],
                    tag: 'visit-photo-${p['id']}',
                    id: p['id'] as int,
                    mine: isOwnVisitPhoto(p, deps.userEmail),
                    pending: p['status'] == 'pending',
                    originKey: photoKeys[p['id'] as int],
                  ),
              ],
              onReport: (p, reason) => deps.reportPhoto(ctx, place, p, reason),
              // Read from the card's list, which replaceOne has reloaded by
              // the time the viewer asks.
              isPending: (p) => photos.any(
                  (q) => q['id'] == p.id && q['status'] == 'pending'),
              // One change at a time, as on the strip, where a busy card
              // offers none: the card has a single busy photo to show.
              onReplace: (p) async =>
                  busyPhotoId == null ? replaceOne(p.id!) : null,
              onDelete: (p) async =>
                  busyPhotoId == null ? deleteOne(p.id!) : false,
            );

        final hasHeaderPhoto =
            place.imageUrl != null && place.imageUrl!.isNotEmpty;
        void openHeaderPhoto() {
          HapticFeedback.mediumImpact();
          PhotoViewer.show(ctx, photos: [
            ViewerPhoto(
              path: place.imageUrl,
              tag: 'place-header-${place.id}',
              originKey: headerPhotoKey,
            ),
          ]);
        }

        // There is no undo, so the second popover asks; its backdrop is the
        // cancel.
        void askToDelete(int id) => ActionPopover.show(
              context: ctx,
              anchorKey: photoKeys[id],
              header: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Delete this photo?', style: GoYoType.heading),
                  const SizedBox(height: GoYoSpace.xs),
                  Text(
                    "It comes off this spot for everyone. This can't be "
                    'undone.',
                    style: GoYoType.subtle,
                  ),
                ],
              ),
              actions: [
                PopoverAction(
                  icon: Icons.delete_outline_rounded,
                  label: 'Delete photo',
                  destructive: true,
                  onSelected: () => deleteOne(id),
                ),
              ],
            );

        void editPhoto(int id) => ActionPopover.show(
              context: ctx,
              anchorKey: photoKeys[id],
              actions: [
                PopoverAction(
                  icon: Icons.photo_library_rounded,
                  label: 'Replace photo',
                  onSelected: () => replaceOne(id),
                ),
                PopoverAction(
                  icon: Icons.delete_outline_rounded,
                  label: 'Delete photo',
                  destructive: true,
                  onSelected: () => askToDelete(id),
                ),
              ],
            );

        if (!photosLoaded) {
          photosLoaded = true;
          refreshPhotos();
        }
        if (!hoursRequested) {
          hoursRequested = true;
          deps.fetchHours(place.id).then((w) {
            if (w != null && ctx.mounted) setSheetState(() => week = w);
          });
        }
        if (!trailheadsRequested && place.trailheadsEnabled) {
          trailheadsRequested = true;
          deps.fetchTrailheads(place.id).then((list) {
            if (list != null && ctx.mounted) {
              setSheetState(() => trailheads = list);
            }
          });
        }
        final hoursLine = spotHoursLine(place, week, DateTime.now());

        // DraggableScrollableSheet, not a bare SingleChildScrollView inside a
        // height-capped Container. The old arrangement worked only while the
        // content was short enough not to scroll: once it overflowed — a long
        // description like The Real Mary King's Close at 501 characters — the
        // inner scroll view won every downward drag and the sheet could not be
        // pulled closed. Handing the sheet's own controller to the scroll view
        // is what lets the two share the gesture: scroll while there is more
        // to see, drag the sheet once it is back at the top.
        final sheet = DraggableScrollableSheet(
          initialChildSize: openAt,
          minChildSize: 0.4,
          maxChildSize: 0.94,
          expand: false,
          snap: true,
          snapSizes: snapSizes,
          // The handle lives inside the scroll view, so the whole sheet stays
          // draggable; SoftSheet only supplies the surface.
          builder: (ctx, sheetScrollController) => SoftSheet(
          fill: true,
          handle: false,
          padding: EdgeInsets.zero,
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
                      color: GoYo.lineStrong.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                // ── Game-card header: image + gradient + XP / status badges
                Stack(
                  children: [
                    // Press and hold opens the spot's own picture full
                    // screen, on its own (owner, 2026-11-27); a tap does
                    // nothing, as before. Around the whole picture, not the
                    // image alone: the gradient and title sit over it.
                    Semantics(
                      onLongPress: hasHeaderPhoto ? openHeaderPhoto : null,
                      onLongPressHint:
                          hasHeaderPhoto ? 'view the photo full screen' : null,
                      child: GestureDetector(
                      key: const ValueKey('place-header-photo'),
                      // The Semantics above carries the action and its hint.
                      excludeFromSemantics: true,
                      onLongPress: hasHeaderPhoto ? openHeaderPhoto : null,
                      child: ClipRRect(
                      borderRadius: BorderRadius.circular(GoYoRadius.card),
                      child: AspectRatio(
                        aspectRatio: 1.5,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            place.imageUrl != null && place.imageUrl!.isNotEmpty
                                // The one place worth the full-size file, and
                                // it paints the thumbnail first while that
                                // arrives rather than sitting on a spinner.
                                ? PlaceImage(
                                    key: headerPhotoKey,
                                    path: place.imageUrl,
                                    size: ImageVariant.full,
                                  )
                                : Container(
                                    color: GoYo.surfaceInset,
                                    child: Center(
                                      child: Icon( // ignore: soft-depth -- placeholder art filling the photo slot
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
                                        color: GoYo.brass,
                                        borderRadius: BorderRadius.circular(GoYoRadius.chip),
                                      ),
                                      // onBrass, not white: white on the
                                      // metallic is 3.0:1 in either theme.
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon( // ignore: soft-depth -- sized to the 10.5px badge label
                                            Icons.hourglass_top_rounded,
                                            size: 12,
                                            color: GoYo.onBrass,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            'Pending admin review',
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w900,
                                              color: GoYo.onBrass,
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
                                          ? GoYo.brass
                                          : GoYo.success,
                                      borderRadius: BorderRadius.circular(GoYoRadius.chip),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon( // ignore: soft-depth -- sized to the 10.5px badge label
                                          place.isPaid
                                              ? Icons.payments_rounded
                                              : Icons.money_off_rounded,
                                          size: 12,
                                          color: place.isPaid
                                              ? GoYo.onBrass
                                              : GoYo.onSuccess,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          place.isPaid ? 'Paid' : 'Free',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w900,
                                            color: place.isPaid
                                                ? GoYo.onBrass
                                                : GoYo.onSuccess,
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
                                    style: GoYoType.title.copyWith(color: Colors.white, shadows: const [
                                        Shadow(
                                          color: Colors.black54,
                                          blurRadius: 8,
                                        ),
                                      ]),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    ),
                    ),
                    // XP reward / completed badge. Brass, the palette's colour
                    // for achievement, rather than the purple gradient that no
                    // other screen in the app had ever used; green once earned.
                    Positioned(
                      top: 12,
                      left: 12,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: isCompleted ? GoYo.success : GoYo.brass,
                          borderRadius: BorderRadius.circular(GoYoRadius.pill),
                          boxShadow: GoYo.floatShadow,
                        ),
                        child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: GoYoSpace.md,
                          vertical: GoYoSpace.xs + 2,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isCompleted
                                  ? Icons.check_circle_rounded
                                  : Icons.bolt_rounded,
                              color: isCompleted ? GoYo.onSuccess : GoYo.onBrass,
                              size: GoYoIconSize.small,
                            ),
                            const SizedBox(width: GoYoSpace.xs),
                            Text(
                              isCompleted ? 'COMPLETED' : '+$placeXp XP',
                              style: GoYoType.strongSmall.copyWith(
                                color: isCompleted
                                    ? GoYo.onSuccess
                                    : GoYo.onBrass,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ],
                        ),
                        ),
                      ),
                    ),
                    // Save bookmark
                    Positioned(
                      top: GoYoSpace.sm,
                      right: GoYoSpace.sm,
                      child: SoftIconButton(
                        icon: isSaved
                            ? Icons.bookmark_rounded
                            : Icons.bookmark_outline_rounded,
                        tooltip: isSaved ? 'Remove from saved' : 'Save spot',
                        floating: true,
                        filled: isSaved,
                        circle: true,
                        onPressed: () {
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
                          return SoftPill(
                            label: c.name,
                            tone: SoftTone.accent,
                            leading: CategoryIllustration.has(
                                    iconName: c.iconName, name: c.name)
                                ? CategoryIllustration(
                                    name: c.name,
                                    iconName: c.iconName,
                                    size: GoYoIconSize.small,
                                  )
                                : null,
                          );
                        }).toList(),
                      ),
                    ),
                  ],
                ),
                // Rating is display-only here; rating happens after completing.
                // Nothing at all when nobody has rated it: "0.0" with five empty
                // stars told a traveller a new place was the worst in town. The
                // sheet's own live count, so the row appears once they rate it.
                if (numRatings > 0) const SizedBox(height: 12),
                if (numRatings > 0)
                Row(
                  children: [
                    Text(
                      avgRating.toStringAsFixed(1),
                      style: GoYoType.heading,
                    ),
                    const SizedBox(width: 8),
                    ...List.generate(5, (index) {
                      final starValue = index + 1;
                      final IconData icon = avgRating >= starValue - 0.25
                          ? Icons.star_rounded
                          : avgRating >= starValue - 0.75
                          ? Icons.star_half_rounded
                          : Icons.star_outline_rounded;
                      return Icon(icon,
                          color: GoYo.brass, size: GoYoIconSize.large);
                    }),
                    const SizedBox(width: GoYoSpace.sm),
                    Text(
                      '($numRatings)',
                      style: GoYoType.subtle.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                // ── Opening hours (hidden when nothing is on record). Today's
                //    hours once the week is in; a tap opens all seven days.
                if (hoursLine != null) ...[
                  const SizedBox(height: GoYoSpace.sm),
                  SoftPressable(
                    key: hoursKey,
                    semanticLabel: spotHoursOpenWeek(week)
                        ? 'Opening hours. $hoursLine. Double-tap for the week.'
                        : 'Opening hours. $hoursLine.',
                    onTap: !spotHoursOpenWeek(week) ? null : () => WeeklyHoursPopover.show(
                      context: ctx,
                      anchorKey: hoursKey,
                      initial: week,
                      usualHours: place.hoursLabel,
                      load: () async {
                        final w = await deps.fetchHours(place.id);
                        if (w != null && ctx.mounted) {
                          setSheetState(() => week = w);
                        }
                        return w;
                      },
                    ),
                    builder: (context, s) => Padding(
                      // Pads the row up to a full touch target without
                      // moving its text off the column's edge.
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            place.is24Hours ||
                                    week?.today(DateTime.now()).kind ==
                                        DayHoursKind.allDay
                                ? Icons.access_time_filled_rounded
                                : Icons.schedule_rounded,
                            size: GoYoIconSize.small,
                            color: GoYo.accent,
                          ),
                          const SizedBox(width: GoYoSpace.sm),
                          Flexible(
                            child: Text(
                              hoursLine,
                              style: GoYoType.strongSmall,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (spotHoursOpenWeek(week)) ...[
                            const SizedBox(width: 2),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: GoYoIconSize.small,
                              color: GoYo.textMuted,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
                if (place.description != null &&
                    place.description!.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _Description(text: place.description!),
                ],
                // ── Where the walk starts. The card opens on the
                //    recommended trailhead and its primary route.
                if (trailheads != null && trailheads!.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Builder(builder: (_) {
                    final list = trailheads!;
                    final selected = list.firstWhere(
                      (t) => t.id == selectedTrailheadId,
                      orElse: () => list.firstWhere((t) => t.isRecommended,
                          orElse: () => list.first),
                    );
                    return TrailheadSection(
                      place: place,
                      trailheads: list,
                      selected: selected,
                      onSelect: (t) =>
                          setSheetState(() => selectedTrailheadId = t.id),
                      navigateKey: trailheadNavigateKey,
                      onNavigate: (t) => _navigateToPoint(ctx, deps,
                          t.lat, t.lon, t.name, trailheadNavigateKey),
                      // Over the sheet, not instead of it: Back comes
                      // home to the card.
                      onViewRoutes: (t) =>
                          Navigator.of(ctx, rootNavigator: true).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              TrailheadMapPage(place: place, trailhead: t),
                        ),
                      ),
                    );
                  }),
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
                      const SizedBox(width: GoYoSpace.md),
                      // Round navigate button, filled: next to the slider it
                      // is the other primary action on the sheet.
                      SoftIconButton(
                        key: navigateKey,
                        icon: Icons.navigation_rounded,
                        tooltip: 'Navigate',
                        filled: true,
                        circle: true,
                        size: 58,
                        onPressed: () =>
                            _navigateTo(ctx, deps, place, navigateKey),
                      ),
                    ],
                  ),
                  const SizedBox(height: GoYoSpace.sm),
                  Center(
                    child: Text(
                      'Get within ${OfflineVisitQueue.completionRadiusM(place).round()} m of this spot to complete it',
                      style: GoYoType.caption.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                ] else ...[
                  // ── Mission complete: rate, add photos, share
                  SoftNotice.success(
                    icon: Icons.emoji_events_rounded,
                    title: 'Spot completed — nice one!',
                    message: myRating > 0
                        ? 'Your rating'
                        : 'Rate it, and add a photo for the next traveller.',
                    action: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: List.generate(5, (index) {
                            final starValue = index + 1;
                            // A 40px target per star: a 26px glyph alone
                            // was easy to miss by one.
                            return Semantics(
                              button: true,
                              selected: starValue <= myRating,
                              label: 'Rate $starValue '
                                  'star${starValue == 1 ? '' : 's'}',
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                excludeFromSemantics: true,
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
                                child: SizedBox(
                                  width: 40,
                                  height: 40,
                                  child: Icon(
                                    starValue <= myRating
                                        ? Icons.star_rounded
                                        : Icons.star_outline_rounded,
                                    color: GoYo.brass,
                                    size: GoYoIconSize.large,
                                  ),
                                ),
                              ),
                            );
                          }),
                        ),
                        const SizedBox(height: GoYoSpace.md),
                        Row(
                          children: [
                            // Gone at the limit, and the line below says
                            // why: a dead button explains nothing.
                            if (myPhotoCount < kVisitPhotoLimit)
                            Expanded(
                              child: SoftButton.secondary(
                                // The count is the line below: "Photo (2/3)"
                                // did not fit beside Share and Navigate.
                                label: 'Photo',
                                icon: Icons.add_a_photo_rounded,
                                compact: true,
                                expand: true,
                                loading: addingPhotos,
                                onPressed: addingPhotos
                                    ? null
                                    : () async {
                                  setSheetState(() => addingPhotos = true);
                                  final many = deps.uploadPhotos;
                                  bool ok;
                                  try {
                                    ok = many != null
                                        ? await many(ctx, place.id,
                                            kVisitPhotoLimit - myPhotoCount)
                                        : await deps.uploadPhoto(place.id);
                                  } finally {
                                    if (ctx.mounted) {
                                      setSheetState(() => addingPhotos = false);
                                    }
                                  }
                                  if (ok && ctx.mounted) {
                                    await refreshPhotos();
                                  }
                                },
                              ),
                            ),
                            if (myPhotoCount < kVisitPhotoLimit)
                            const SizedBox(width: GoYoSpace.sm),
                            Expanded(
                              child: SoftButton.secondary(
                                key: shareKey,
                                label: 'Share',
                                icon: Icons.share_rounded,
                                compact: true,
                                expand: true,
                                loading: sharing,
                                onPressed: sharing
                                    ? null
                                    : () async {
                                        setSheetState(() => sharing = true);
                                        try {
                                          await _sharePlace(
                                              deps, place, _originOf(shareKey));
                                        } finally {
                                          if (ctx.mounted) {
                                            setSheetState(() => sharing = false);
                                          }
                                        }
                                      },
                              ),
                            ),
                            const SizedBox(width: GoYoSpace.sm),
                            SoftIconButton(
                              key: navigateKey,
                              icon: Icons.navigation_rounded,
                              tooltip: 'Navigate',
                              filled: true,
                              circle: true,
                              onPressed: () =>
                                  _navigateTo(ctx, deps, place, navigateKey),
                            ),
                          ],
                        ),
                        // Only once a load has said how many: an unread
                        // count is not zero.
                        if (photosKnown && myPhotoCount > 0) ...[
                          const SizedBox(height: GoYoSpace.sm),
                          Text(
                            myPhotoCount >= kVisitPhotoLimit
                                ? "You've added $kVisitPhotoLimit photos, the "
                                    'most for one spot. Press and hold one of '
                                    'yours below to replace or delete it.'
                                : "You've added $myPhotoCount of "
                                    '$kVisitPhotoLimit photos. Press and hold '
                                    'one of yours below to replace or delete '
                                    'it.',
                            style: GoYoType.caption,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                // ── Traveler photo wall
                if (photos.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Text(
                    'Traveler photos',
                    style: GoYoType.strong,
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 86,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: photos.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (_, i) {
                        final id = photos[i]['id'] as int;
                        final mine = isOwnVisitPhoto(photos[i], deps.userEmail);
                        return _VisitPhotoTile(
                          key: ValueKey('visit-photo-$id'),
                          anchorKey: photoKeys.putIfAbsent(id, GlobalKey.new),
                          path: photos[i]['image_url'],
                          mine: mine,
                          busy: busyPhotoId == id,
                          pending: photos[i]['status'] == 'pending',
                          position: i + 1,
                          count: photos.length,
                          onOpen: () => openPhoto(i),
                          onEdit: mine && busyPhotoId == null
                              ? () => editPhoto(id)
                              : null,
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          ),
        );
        return Stack(
          children: [
            sheet,
            // Where the card's messages show. Every host tells its page's
            // ScaffoldMessenger, which shows a message on each Scaffold it
            // knows; the page's own sits under the card, so a refusal was
            // only read once the card was closed. This one rides on top.
            // It takes no touches, so the card under it still gets them.
            const Positioned.fill(
              child: IgnorePointer(
                child: Scaffold(backgroundColor: Colors.transparent),
              ),
            ),
          ],
        );
      },
    ),
    ),
  );
}

/// One photo on the spot card's wall.
///
/// A tap opens any of them full screen, for everyone who can see the spot.
/// The traveller's own carry a small pencil and open Replace / Delete on a
/// long-press (the press is felt on the way down, through SoftPressable), and
/// from the viewer's menu. While a change is under way the old picture stays,
/// dimmed under a spinner, until the server has answered.
class _VisitPhotoTile extends StatelessWidget {
  final GlobalKey? anchorKey;
  final dynamic path;
  final bool mine;
  final bool busy;

  /// Held for review: only its owner sees it, and the tile says so.
  final bool pending;
  final int position;
  final int count;
  final VoidCallback onOpen;
  final VoidCallback? onEdit;

  const _VisitPhotoTile({
    super.key,
    required this.anchorKey,
    required this.path,
    required this.mine,
    required this.busy,
    this.pending = false,
    required this.position,
    required this.count,
    required this.onOpen,
    required this.onEdit,
  });

  static const double _side = 86;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(GoYoRadius.chip);
    final image = PlaceImage(
      path: path,
      size: ImageVariant.thumb,
      width: _side,
      height: _side,
      borderRadius: radius,
    );
    final where = '$position of $count';
    if (!mine) {
      return SoftPressable(
        onTap: onOpen,
        semanticLabel: "A traveller's photo, $where. Opens full screen",
        builder: (context, _) =>
            SizedBox(key: anchorKey, width: _side, height: _side, child: image),
      );
    }
    return SoftPressable(
      onTap: onOpen,
      onLongPress: onEdit,
      semanticLabel: busy
          ? 'Your photo, $where, saving'
          : 'Your photo, $where${pending ? ', waiting for review' : ''}. '
              'Opens full screen; press and hold to replace or delete it',
      builder: (context, _) => SizedBox(
        key: anchorKey,
        width: _side,
        height: _side,
        child: Stack(
          children: [
            image,
            // Waiting for review: other travellers do not see it yet.
            if (pending)
              Positioned(
                left: GoYoSpace.xs,
                bottom: GoYoSpace.xs,
                child: DecoratedBox(
                  key: const ValueKey('visit-photo-pending'),
                  decoration: BoxDecoration(
                    color: GoYo.abyss.withValues(alpha: 0.72),
                    shape: BoxShape.circle,
                  ),
                  child: const Padding(
                    padding: EdgeInsets.all(GoYoSpace.xs),
                    child: Icon(
                      Icons.schedule_rounded,
                      size: GoYoIconSize.small,
                      color: GoYo.brass,
                    ),
                  ),
                ),
              ),
            Positioned(
              top: GoYoSpace.xs,
              right: GoYoSpace.xs,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  // A photo's scrim: dark on any picture, light or dark theme.
                  color: GoYo.abyss.withValues(alpha: 0.72),
                  shape: BoxShape.circle,
                ),
                child: const Padding(
                  padding: EdgeInsets.all(GoYoSpace.xs),
                  child: Icon(
                    Icons.edit_rounded,
                    size: GoYoIconSize.small,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
            if (busy)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: GoYo.abyss.withValues(alpha: 0.5),
                    borderRadius: radius,
                  ),
                  child: const Center(
                    child: SizedBox.square(
                      dimension: GoYoIconSize.regular,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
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
    final style = GoYoType.body.copyWith(color: GoYo.textMuted, height: 1.5);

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
              duration: GoYoMotion.quick,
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
                        style: GoYoType.strongSmall.copyWith(color: GoYo.accent),
                      ),
                      const SizedBox(width: 2),
                      AnimatedRotation(
                        turns: _expanded ? 0.5 : 0,
                        duration: GoYoMotion.quick,
                        child: Icon(Icons.keyboard_arrow_down_rounded,
                            size: GoYoIconSize.small, color: GoYo.accent),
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
