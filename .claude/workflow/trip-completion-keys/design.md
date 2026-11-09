# Trip-scoped completion marks — design

## Problem
A traveller's "visited" ticks on itinerary stops lived in one device-wide set
keyed only `dayIndex:placeId`. Two trips that both visit place 45 on day 1
share the key `0:45`, so visiting it in trip A struck it through in trip B, and
because the last struck stop auto-ticks its day, B's day 1 could be marked
complete (and sent to the server's `completed_days` for that record) without
the traveller going anywhere. A second leak: the spot sheet's `onChanged`
fired on any change (save, rate) and marked the stop done whenever the place
was in the account-wide check-in set, so opening a place you checked in at on
an earlier trip and bookmarking it struck it on this one.

## How trips are identified (found)
- Server History: `saved_itineraries.id` (Postgres sequence; never reused).
  Holds `completed_days` CSV per record; no spot marks.
- Guest History (`GuestStore`): negative epoch-ms ids.
- Device Save button (`LocalItineraryStore`): negative epoch-ms ids, a
  separate store; one trip can be in History AND saved locally.
- `completed_days` is already per record; the app syncs it to every record
  the trip on screen lives in (`activeHistoryId`, `_localSaveId`).

## Approach
Key spot marks by the **record** the trip lives in, exactly as
`completed_days` already is: `history:<id>` (server or guest) and
`local:<id>`. Within a record a stop is `dayIndex:stop`, `stop` = place id
(or name for a placeless leg), plus `#n` for the n-th repeat of the same
place on the same day. Stored as one JSON map in SharedPreferences
(`itinerary_completed_spots_by_trip`). The trip on screen loads its own set
when opened and writes to every record key it has.

- `_localSaveId` moves into `ItineraryGlobalState` (`activeLocalSaveId`) so
  the Home card's open path can set/reset it (it used to leave a stale one).
- `beginTrip()` is the one switch point: ids, days, spot set, and a
  generation counter so a slow History save or mark-load can't attach to the
  next trip.
- The sheet marks a stop only for a check-in made while that sheet was open.

Rejected: a client-generated trip UUID inside plan/payload JSON — needs the
plan model and every rebuild path to carry it (the "rebuild from defaults"
bug shape), and the other session is changing the plan/payload now.
Rejected: a server `completed_spots` column — backend + migration for data
that has always been device-local.

## Scope
In: `itinerary_state.dart` (completion fields + trip ids), `saved_page.dart`
(completion + id plumbing), `home_page.dart` (upcoming-trip open path), tests.
Out: `itinerary_map_page.dart` (still strikes stops from the account-wide
check-in set — other session's file, follow-up), check-in/XP/coins, backend.

## Data & API changes
None on the server. Prefs: new key `itinerary_completed_spots_by_trip`;
legacy key `itinerary_completed_spots` removed on first load (unattributable,
dropped). Fields touched in `ItineraryGlobalState`: `completedSpots`,
`completedDays` (via beginTrip), `activeHistoryId`, new `activeLocalSaveId`,
new `tripGeneration`.

## Rewards
XP and coins come only from `POST .../complete` check-ins (GPS-verified,
once per place per account). Neither spot marks nor `completed_days` award
anything; `completed_days` feeds only `traveled_places` on a matched profile.
Nothing here can award or lose an award.

## Risks & unknowns
- Upgraded users lose individual stop strike-throughs once (day ticks stay).
- Marks made before a trip has any record (History save offline) live in
  memory only, as day ticks already do.
