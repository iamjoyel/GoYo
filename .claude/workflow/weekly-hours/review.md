# Weekly opening hours: code review (2026-11-11, /code-review high)

There are no Critical or Major findings.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | Popover rows overflowed at large text sizes: the hours label was not flexible inside a fixed 320 dp card. | **Fixed.** The label is now `Flexible` and the card width scales with `textScaler`. A test runs at 1.6x. |
| 2 | Minor | The popover had no height cap, so it ran off a short screen (phone in landscape). | **Fixed.** `maxHeight` is set and the days scroll. A test runs at 360 dp tall. |
| 3 | Minor | `persist: true` left a prefs entry for every spot ever opened (Android rewrites the whole prefs file). | **Fixed.** The week is cached in memory only, for 1 h. |
| 4 | Minor | With half-set usual hours (only an opening time), the line said "Opens 09:00" while the popover said "Hours not listed" for every day. | **Fixed.** In that case the line keeps its text but has no chevron and no tap. Tested. |
| 5 | Minor | Edited hours appeared one open late, because a 6 h cached copy was served first. | **Fixed (mitigated).** The memory-only cache lasts at most 1 h and is gone on restart. |
| 6 | Nit | "Today" is the device's weekday, not the spot's. | **Accepted.** Spots carry no time zone, and they are all in the UK today. A traveller elsewhere near midnight sees the neighbouring day. |
| 7 | Nit | The popover's scrim/position shell duplicates `TripNotesPopover`'s. | **Accepted for now.** Sharing it means rewriting an existing file (surgical-diff rule). It is a candidate for a small follow-up that extracts one info-popover layer. |

## Deliberate deviation from the plan

The plan said "Open 24 hours" only for blank days. The existing planner contract
(`test_24_hour_place_is_open_at_every_minute_regardless_of_other_fields`) says
`is_24_hours` wins over every row, closed rows included. That contract was kept, so
the card and the planner still agree.

## Rule mismatch fixed

The admin editor already told admins that the single opening window "stays as the
fallback for any day left blank here" (`Locations.tsx`). The planner treated a
blank day as closed instead. It now follows the editor.

## Device check (OnePlus Nord, side-by-side `.nearbydev` build; the Play app was not touched)

- The spot card showed "Today 10:00 – 14:00 ›" on a Wednesday.
- A tap opened the week: Monday Closed (muted), the blank Tuesday on the usual 09:00–17:00, Wednesday
  highlighted, and "Last entry 30 min before closing".
- It closes from the button, the scrim, or Back, and Back leaves the spot sheet open.
- Checked in both light and dark themes. The card is centred after the first device pass.
- The offline path could not be exercised on the device (it would need the phone's settings changed).
  It is covered by widget tests.
