/// The + beside a chat's text field: one of the traveller's saved trips, sent
/// to that chat.
library;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../models/place_model.dart';
import '../services/app_routing.dart';
import '../services/local_itinerary_store.dart';
import '../widgets/action_popover.dart';
import 'share_trip_page.dart';
import 'trip_share_api.dart';

/// Ask which saved trip, in a card that grows out of [anchorKey], and open the
/// page that shares it with [to] alone. True once it was sent.
Future<bool> shareSavedTrip(
  BuildContext context, {
  required GlobalKey anchorKey,
  required TripChat to,
}) async {
  FocusScope.of(context).unfocus();
  // Newest first, as they are kept.
  final saved = await LocalItineraryStore.list();
  if (!context.mounted) return false;
  Map<String, dynamic>? chosen;
  await ActionPopover.show(
    context: context,
    anchorKey: anchorKey,
    header: Text(
        saved.isEmpty
            ? 'You have no saved trips yet. Plan one and save it, then share '
                'it here.'
            : 'Share a saved trip',
        style: saved.isEmpty ? GoYoType.subtle : GoYoType.heading),
    actions: [
      for (final trip in saved)
        PopoverAction(
          icon: Icons.map_rounded,
          label: switch (trip['name']) {
            final String name when name.trim().isNotEmpty => name.trim(),
            _ => 'My trip',
          },
          onSelected: () => chosen = trip,
        ),
      if (saved.isEmpty)
        PopoverAction(
          icon: Icons.add_rounded,
          label: 'Plan a trip',
          onSelected: () =>
              AppRouting.openTab.value = NotificationTarget.planner,
        ),
    ],
  );
  final trip = chosen;
  if (trip == null || !context.mounted) return false;
  final plan = _planOf(trip);
  if (plan == null) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
          const SnackBar(content: Text("That saved trip can't be read.")));
    return false;
  }
  final prefs = await SharedPreferences.getInstance();
  if (!context.mounted) return false;
  return await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ShareTripPage(
            email: prefs.getString('user_email') ?? '',
            plan: plan,
            payload: switch (trip['payload']) {
              final Map payload when payload.isNotEmpty =>
                Map<String, dynamic>.from(payload),
              _ => null,
            },
            only: to,
          ),
        ),
      ) ??
      false;
}

/// Null for one kept by another version of the app, or damaged since.
ItineraryPlan? _planOf(Map<String, dynamic> trip) {
  try {
    final plan =
        ItineraryPlan.fromJson(Map<String, dynamic>.from(trip['plan'] as Map));
    return plan.days.isEmpty ? null : plan;
  } catch (_) {
    return null;
  }
}
