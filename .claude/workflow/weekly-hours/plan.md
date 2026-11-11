# Weekly opening hours on the spot card

## Context

**What the spot card does today.** It shows a single opening–closing line (`PlaceModel.hoursLabel`, from
the legacy `opening_time` / `closing_time` / `is_24_hours` fields). It cannot be tapped.

**What the server already has.** Admins can enter per-day hours: the `place_hours` table, edited through
the admin route `GET/PUT /api/admin/places/{id}/hours`. The app never receives them; the code says
"Nothing else reads this yet". So a place that is closed on Mondays still shows "09:00 – 17:00" every
day.

**Owner's request (2026-11-11).**
- Tapping the time on the spot card shows the week's hours, all 7 days, in the house UI.
- A day the admin left blank uses the place's usual opening and closing hours.
- The time line shows today's hours, with a chevron.

**A rule mismatch this fixes.**
- `PlaceHours`' docstring says per-day rows override only the days they cover.
- The trip planner (`itinerary/hours.py` `build_weekly_hours`) uses the usual hours only when there are
  no rows at all, and treats a blank day as closed.
- The owner's answer matches the docstring. One shared resolver now serves both the card and the planner,
  so they can't disagree.

## Rule for one day (weekday 0 = Monday … 6 = Sunday)

1. A row with `closed = true` → **Closed**.
2. A row with both `opens` and `closes` → that window. Overnight windows such as 22:00 – 02:00 are allowed.
3. Anything else (no row, or a blank or half-filled row) → the place's **usual hours**:
   - **Open 24 hours** if `is_24_hours`;
   - otherwise the `opening_time` – `closing_time` window if both parse;
   - otherwise **Hours not listed** (unknown, never shown as "closed").

`last_admission_minutes` stays a separate "last entry" note.

## Backend

### 1. `backend/itinerary/hours.py`

- Add a pure `resolve_week(weekday_rows, opening_time, closing_time, is_24_hours)`. It returns 7 day
  entries (`weekday`, `kind` = `open` | `closed` | `all_day` | `unlisted`, `opens`, `closes`) built
  with the rule above, reusing `_parse_hhmm`.
- Rebuild `build_weekly_hours` on top of it, so the planner follows the same rule.
  - Its `hours_known` meaning stays.
  - An `unlisted` day reads as open/unknown, the same as today's "nothing on record".
- Update the cases in `test_hours.py` that encode the old "blank day = closed" behaviour. This changes
  plans for places with partly filled weeks: a blank day becomes plannable.

### 2. `backend/main.py`: new `GET /api/app/places/{place_id}/hours`

- Same visibility as the app's other place sub-resources (check `/api/app/places/{id}/photos` and
  mirror it): approved places, plus a pending one for the requester who created it. Otherwise 404.
- Returns `{"days": [7 × {weekday, kind, opens, closes}], "last_admission_minutes": int|null}`.
- Built with `resolve_week`, from the same `PlaceHours` rows plus legacy fields that
  `_plan_hours_by_place_id` reads.
- Read-only, so there's no schema change and no migration.

### 3. Backend tests

- New `backend/test_app_place_hours.py`, registered in `.github/workflows/ci-backend.yml`. It covers:
  - Closed Monday;
  - a blank Tuesday falling back to the usual hours;
  - a blank day with no usual hours → `unlisted`;
  - 24 hours;
  - overnight;
  - a pending place hidden from others;
  - an unknown id → 404.
- Each test is run red first.

## App (flutter_app) — apple-design skill before any UI work; house popover, not a bottom sheet

### 4. `lib/models/place_hours.dart` (new)

- `WeekHours.fromJson` parses the response.
- `today(DateTime now)` maps Dart's weekday (1 = Monday) to the server's 0–6.
- `dayLabel(...)` returns "09:00 – 17:00", "Closed", "Open 24 hours" or "Hours not listed", in the same
  en-dash style as `hoursLabel`.

### 5. `lib/widgets/weekly_hours_popover.dart` (new)

`WeeklyHoursPopover.show(context, anchorKey, …)` follows `lib/widgets/trip_notes_popover.dart`, the
house info popover:
- a blurred scrim;
- a translucent card that grows out of the tapped line, closed by the scrim, a close button or Back;
- reduced motion respected.

Contents:
- **Title:** "Opening hours".
- **Day rows:** seven rows, Monday to Sunday. Today is bold, with an accent marker. "Closed" and
  "Hours not listed" are muted.
- **Last entry:** a "Last entry N min before closing" note when it is set.
- **Loading:** a quiet placeholder while the week loads.
- **On failure:** "Couldn't load this week's hours" with **Try again**, plus the usual hours line when
  there is one. A failed request is never shown as the hours.

### 6. `lib/widgets/place_sheet.dart`, the opening-hours row (~line 660)

- **Fetch:** load the week when the sheet opens, through a new optional `fetchHours` on `PlaceSheetDeps`.
  - Its default uses `ApiCache.instance.get(persist: true, ttl: 6 h)`, so a revisit or an offline open
    shows it at once.
  - Tests inject a fake.
- **Tap:** the row becomes a tappable soft control that opens the popover, with a trailing chevron.
- **Label:**
  - once loaded: "Today 09:00 – 17:00", "Closed today" or "Open 24 hours today";
  - until then, or on failure: the current `hoursLabel`.
- **When the row shows:** when either the legacy label or a loaded week has anything listed. Today a place
  with only per-day hours shows no row at all.
- **Screen readers:** a label such as "Opening hours. Today 9:00 to 17:00. Double-tap for the week."
- Surgical diff; no `dart format`.

### 7. Flutter tests

- **`test/place_hours_test.dart`:** parsing, `today()`, and every label kind.
- **`test/weekly_hours_popover_test.dart`:** 7 rows, today highlighted, the blank day already resolved
  by the server, the error state and its retry.
- **Place sheet:** the row shows today's hours, opens the popover when tapped, and falls back to the
  legacy label when the fetch fails.

## Verification

- **Backend:** run the CI test list, with the local env set as usual (scratch SQLite, R2 and Resend
  blanked).
- **App:** `flutter analyze --no-fatal-infos` and the full `flutter test`.
- **Emulator** (debug build against the local backend, with the admin editor setting hours on one spot:
  Monday closed, Tuesday blank, Wednesday 10:00–14:00):
  - the card shows today's hours with a chevron;
  - a tap opens the week, with Tuesday showing the usual hours;
  - Back and a tap on the scrim both close it;
  - airplane mode shows the cached week (or the error state on first open);
  - check light and dark themes. Take screenshots.
- **`/code-review` (high)**, then a PR. Don't merge or deploy until asked.

## Shipping

- **Backend:** can deploy on its own. Old builds don't call the new route. The planner change applies
  as soon as it's deployed.
- **App:** the spot card change ships in the next build (1.0.1+49 or later).
