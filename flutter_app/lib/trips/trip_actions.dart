/// What can be done with a shared trip from the chat it is in.
library;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../groups/group_api.dart';
import '../services/local_itinerary_store.dart';
import '../widgets/action_popover.dart';
import '../widgets/soft.dart';
import 'shared_trip.dart';
import 'shared_trip_page.dart';
import 'trip_share_api.dart';

/// Open the whole of it. True when they want to talk about it afterwards, which
/// is offered only if they [canDiscuss] it.
Future<bool> openSharedTrip(BuildContext context, SharedTripCard trip,
    {bool canDiscuss = true}) async {
  final ref = trip.ref;
  if (ref == null) return false;
  final prefs = await SharedPreferences.getInstance();
  if (!context.mounted) return false;
  return await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => SharedTripPage(
              ref: ref,
              email: prefs.getString('user_email') ?? '',
              canDiscuss: canDiscuss),
        ),
      ) ??
      false;
}

/// The part of a message's menu that is about the trip it carries. [group] says
/// which kind of chat [messageId] is in, and [onStopped] is called once the trip
/// cannot be opened from there any more.
List<PopoverAction> tripActions(
  BuildContext context,
  SharedTripCard trip, {
  required int messageId,
  required bool group,
  required VoidCallback onStopped,
}) {
  final ref = trip.ref;
  if (!trip.shared || ref == null) return const [];
  return [
    if (trip.mine)
      PopoverAction(
        icon: Icons.link_off_rounded,
        label: 'Stop sharing',
        onSelected: () async {
          if (!context.mounted || !await _confirmStop(context)) return;
          if (!context.mounted) return;
          final messenger = ScaffoldMessenger.of(context);
          try {
            await const TripShareApi().stop(ref, messageId, group: group);
          } on GroupFailure catch (e) {
            // Not there to be stopped is as good as stopped.
            if (!e.gone) {
              _say(messenger, 'Still shared. ${e.message}');
              return;
            }
          }
          if (context.mounted) onStopped();
        },
      )
    else
      PopoverAction(
        icon: Icons.bookmark_add_outlined,
        label: 'Save trip',
        onSelected: () async {
          if (!context.mounted) return;
          final messenger = ScaffoldMessenger.of(context);
          String said;
          try {
            said = await LocalItineraryStore.hasShared(ref)
                ? _alreadySaved
                : await keepSharedTrip(await const TripShareApi().open(ref));
          } on GroupFailure catch (e) {
            said = e.gone
                ? 'Not saved: this trip is no longer shared.'
                : 'Not saved. ${e.message}';
          }
          _say(messenger, said);
        },
      ),
  ];
}

const _alreadySaved = 'Already in your saved trips.';

/// Keep a copy with the traveller's own saved trips. Answers with what to say.
Future<String> keepSharedTrip(SharedTrip trip) async {
  if (await LocalItineraryStore.hasShared(trip.card.ref!)) return _alreadySaved;
  await LocalItineraryStore.save(
    name: trip.card.title,
    payload: trip.payloadToSave,
    plan: trip.plan.toJson(),
    sharedRef: trip.card.ref,
  );
  return 'Saved on this device. It is with your saved itineraries.';
}

void _say(ScaffoldMessengerState messenger, String line) => messenger
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(line)));

Future<bool> _confirmStop(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop sharing this trip?'),
        content: const Text("It can't be opened from this chat any more. "
            'Copies people have already saved stay with them.'),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.destructive(
            label: 'Stop sharing',
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    ) ??
    false;
