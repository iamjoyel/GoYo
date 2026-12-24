/// The whole of a trip somebody shared, to read.
library;

import 'package:flutter/material.dart';

import '../api_config.dart';
import '../app_theme.dart';
import '../groups/group_api.dart';
import '../itinerary_map_page.dart';
import '../models/itinerary_state.dart' show shortPlaceLabel;
import '../models/place_model.dart';
import '../saved_page.dart'
    show clock12, compactDuration, freeTimeLabel, legTravelMode, travelBadgeText;
import '../services/local_itinerary_store.dart';
import '../services/saved_spots_store.dart';
import '../widgets/action_popover.dart';
import '../widgets/place_image.dart';
import '../widgets/place_sheet.dart';
import '../widgets/report_reasons.dart';
import '../widgets/soft.dart';
import 'shared_trip.dart';
import 'trip_actions.dart';
import 'trip_link_api.dart';
import 'trip_share_api.dart';

/// Pops with true when they want to talk about it in the chat it came from.
///
/// It never touches ItineraryGlobalState: the traveller's own trip stays the
/// one that is open in the planner.
class SharedTripPage extends StatefulWidget {
  const SharedTripPage(
      {super.key,
      required this.ref,
      required this.email,
      this.byLink = false,
      bool canDiscuss = true})
      : canDiscuss = canDiscuss && !byLink;

  final String ref;

  /// The reader's own, for what the map shows of their places.
  final String email;

  /// They came by a link: there is no chat to talk about it in, and no message
  /// there to report.
  final bool byLink;

  /// Not in a chat they can only read, either.
  final bool canDiscuss;

  @override
  State<SharedTripPage> createState() => _SharedTripPageState();
}

class _SharedTripPageState extends State<SharedTripPage> {
  SharedTrip? _trip;
  GroupFailure? _failure;
  bool _saved = false;
  bool _saving = false;
  final _moreKey = GlobalKey();

  Future<void> _report(SharedTrip trip) async {
    final reason = await askReportReason(context,
        title: 'Report this trip', quoted: trip.card.title);
    if (reason == null || !mounted) return;
    String said;
    try {
      await const TripLinkApi().report(widget.ref, reason);
      said = 'Reported. Our team will review this trip.';
    } on GroupFailure catch (e) {
      said = 'Not reported. ${e.message}';
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(said)));
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_failure != null) setState(() => _failure = null);
    try {
      final trip = await const TripShareApi().open(widget.ref);
      final saved = await LocalItineraryStore.hasShared(widget.ref);
      if (!mounted) return;
      setState(() {
        _trip = trip;
        _saved = saved;
      });
    } on GroupFailure catch (e) {
      if (mounted) setState(() => _failure = e);
    }
  }

  Future<void> _save() async {
    final trip = _trip;
    if (trip == null || _saving) return;
    setState(() => _saving = true);
    final said = await keepSharedTrip(trip);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saved = true;
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(said)));
  }

  void _openMap(SharedTrip trip) => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ItineraryMapPage(
            plan: trip.plan,
            travelMode: tripTravelMode(trip.plan.summary, trip.payload),
            userEmail: widget.email,
            shared: true,
          ),
        ),
      );

  void _openPlace(PlaceModel place) => showPlaceSheet(
        context,
        place,
        PlaceSheetDeps.standalone(
          context: context,
          userEmail: widget.email,
          savedPlaceIds: {...SavedSpotsStore.instance.ids},
          userRatings: {},
        ),
      );

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final trip = _trip;
    final gutter = GoYoLayout.sideGutterOf(context);
    final mappable = trip != null &&
        trip.plan.days.any((d) => d.legs.any((l) =>
            l.type == 'spot' && l.latitude != null && l.longitude != null));
    return Scaffold(
      backgroundColor: GoYo.ground,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, GoYoSpace.md, gutter, 0),
              child: SoftPageHeader(
                title: 'Shared trip',
                actions: [
                  if (mappable)
                    SoftIconButton(
                      icon: Icons.map_rounded,
                      tooltip: 'Map',
                      onPressed: () => _openMap(trip),
                    ),
                  if (widget.byLink && trip != null && !trip.card.mine)
                    SoftIconButton(
                      key: _moreKey,
                      icon: Icons.more_vert_rounded,
                      tooltip: 'More',
                      onPressed: () => ActionPopover.show(
                        context: context,
                        anchorKey: _moreKey,
                        actions: [
                          PopoverAction(
                            icon: Icons.flag_rounded,
                            label: 'Report',
                            destructive: true,
                            onSelected: () => _report(trip),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: GoYoSpace.md),
            Expanded(child: _body(trip, gutter)),
            if (trip != null && (widget.canDiscuss || !trip.card.mine))
              Padding(
                padding: EdgeInsets.fromLTRB(
                    gutter, GoYoSpace.md, gutter, GoYoSpace.md),
                child: Row(
                  children: [
                    if (widget.canDiscuss)
                      Expanded(
                        child: SoftButton.secondary(
                          label: 'Discuss',
                          icon: Icons.chat_bubble_outline_rounded,
                          expand: true,
                          onPressed: () => Navigator.pop(context, true),
                        ),
                      ),
                    if (!trip.card.mine) ...[
                      if (widget.canDiscuss) const SizedBox(width: GoYoSpace.md),
                      Expanded(
                        child: SoftButton.primary(
                          label: _saved ? 'Saved' : 'Save',
                          icon: _saved
                              ? Icons.bookmark_added_rounded
                              : Icons.bookmark_add_outlined,
                          expand: true,
                          loading: _saving,
                          onPressed: _saved ? null : _save,
                        ),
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

  Widget _body(SharedTrip? trip, double gutter) {
    final failure = _failure;
    if (failure != null) {
      return Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: failure.gone
              ? SoftEmptyState(
                  icon: Icons.link_off_rounded,
                  title: 'This trip is no longer shared',
                  message: widget.byLink
                      ? 'The link to it was stopped or has run out, or you '
                          'are not connected any more.'
                      : 'Whoever shared it took it back, or you are not in '
                          'that chat any more.',
                )
              : SoftNotice.error(
                  title: "Couldn't load this trip",
                  message: failure.message,
                  action: SoftButton.secondary(
                      label: 'Try again', compact: true, onPressed: _load),
                ),
        ),
      );
    }
    if (trip == null) {
      return Center(child: CircularProgressIndicator(color: GoYo.accent));
    }
    final rows = <Widget Function()>[
      () => _summary(trip),
      for (final (i, day) in trip.plan.days.indexed) ...[
        () => _dayHeader(i + 1, day),
        for (final (at, leg) in day.legs.indexed)
          () => _leg(trip, leg, first: at == 0),
      ],
    ];
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(gutter, 0, gutter, GoYoSpace.lg),
      itemCount: rows.length,
      itemBuilder: (_, i) => rows[i](),
    );
  }

  Widget _summary(SharedTrip trip) {
    final card = trip.card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (card.coverUrl != null) ...[
          PlaceImage(
            path: card.coverUrl,
            size: ImageVariant.full,
            width: double.infinity,
            height: 200,
            borderRadius: BorderRadius.circular(GoYoRadius.card),
          ),
          const SizedBox(height: GoYoSpace.lg),
        ],
        Text(card.title, style: GoYoType.title),
        const SizedBox(height: GoYoSpace.xs),
        Text(
          [?card.destination, if (card.when.isNotEmpty) card.when].join(' · '),
          style: GoYoType.subtle,
        ),
      ],
    );
  }

  Widget _dayHeader(int number, ItineraryDay day) {
    final date = DateTime.tryParse(day.date);
    return Padding(
      padding:
          const EdgeInsets.only(top: GoYoSpace.xxl, bottom: GoYoSpace.sm),
      child: Semantics(
        header: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              ['Day $number', if (date != null) tripDates(date, null)]
                  .join(' · '),
              style: GoYoType.heading,
            ),
            if (day.theme != null) Text(day.theme!, style: GoYoType.subtle),
          ],
        ),
      ),
    );
  }

  /// One thing in a day. Whatever the copy leaves out is left out here as well:
  /// with the stay hidden it has no times, and no way there.
  Widget _leg(SharedTrip trip, ItineraryLeg leg, {required bool first}) {
    final time = clock12(leg.type == 'stay' && first
        ? leg.departureTime ?? leg.arrivalTime
        : leg.arrivalTime ?? leg.departureTime);
    final minutes = leg.visitDurationMinutes ?? leg.durationMinutes;
    final length = minutes == null ? null : compactDuration(minutes);
    switch (leg.type) {
      case 'spot':
        return _spot(trip.places[leg.placeId], leg, time, length);
      case 'travel':
        // To or from the stay they kept to themselves.
        if (leg.distanceKm == null && minutes == null) {
          return const SizedBox.shrink();
        }
        final mode = legTravelMode(leg, trip.plan.summary, trip.payload);
        final (icon, name) = switch (mode) {
          'walking' => (Icons.directions_walk_rounded, 'walk'),
          'cycling' => (Icons.directions_bike_rounded, 'cycle'),
          'transit' => (Icons.directions_bus_rounded, 'transit'),
          'driving' => (Icons.directions_car_rounded, 'drive'),
          _ => (Icons.route_rounded, 'on the way'),
        };
        return _small(
            icon,
            travelBadgeText(
                distanceKm: leg.distanceKm,
                durationMinutes: leg.durationMinutes,
                modeName: name));
      case 'meal':
        return _small(
            leg.meal == 'dinner'
                ? Icons.dinner_dining_rounded
                : Icons.lunch_dining_rounded,
            [
              leg.name ??
                  switch (leg.meal) {
                    'dinner' => 'Dinner',
                    'lunch' => 'Lunch',
                    _ => 'Meal',
                  },
              ?time,
              ?length,
            ].join(' · '));
      case 'break':
        return _small(Icons.local_cafe_rounded,
            ['Break', ?time, ?length].join(' · '));
      case 'free':
        return _small(Icons.explore_rounded,
            freeTimeLabel(time, minutes));
      case 'stay':
        final whose = trip.card.mine ? 'your stay' : 'where they stay';
        final name = leg.name == null ? whose : shortPlaceLabel(leg.name!);
        return _small(first ? Icons.flag_rounded : Icons.night_shelter_rounded,
            [first ? 'From $name' : 'Back to $name', ?time].join(' · '));
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _small(IconData icon, String text) => Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.md, vertical: GoYoSpace.sm),
        child: Row(
          children: [
            Icon(icon, size: GoYoIconSize.small, color: GoYo.accent),
            const SizedBox(width: GoYoSpace.sm),
            Expanded(child: Text(text, style: GoYoType.caption)),
          ],
        ),
      );

  Widget _spot(
      PlaceModel? place, ItineraryLeg leg, String? time, String? length) {
    final when = [?time, ?length].join(' · ');
    final categories = [
      for (final c in place?.categories ?? const <CategoryModel>[])
        if (c.name.isNotEmpty) c.name,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: GoYoSpace.xs + 2),
      child: SoftPressable(
        onTap: place == null ? null : () => _openPlace(place),
        builder: (context, s) => SoftSurface(
          radius: GoYoRadius.card,
          pressed: s.pressed,
          ring: s.focused ? GoYo.accent : null,
          ringWidth: 2,
          padding: const EdgeInsets.all(GoYoSpace.sm + 2),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(GoYoRadius.control),
                child: (place?.imageUrl ?? '').isNotEmpty
                    ? PlaceImage(
                        path: place!.imageUrl,
                        size: ImageVariant.thumb,
                        width: 64,
                        height: 64)
                    : Container(
                        width: 64,
                        height: 64,
                        color: GoYo.surfaceInset,
                        child: Icon(Icons.landscape_rounded,
                            size: GoYoIconSize.large, color: GoYo.textMuted),
                      ),
              ),
              const SizedBox(width: GoYoSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(leg.name ?? place?.placeName ?? 'A place not shown',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GoYoType.strong),
                    if (categories.isNotEmpty)
                      Text(categories,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoYoType.caption),
                    if (when.isNotEmpty) Text(when, style: GoYoType.caption),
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
