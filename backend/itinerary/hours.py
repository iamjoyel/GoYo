"""Weekly opening-hours engine for the itinerary pipeline (Task A3, GREEN).

Turns the raw, DB-shaped hours data for a place -- the new per-weekday
`place_hours` rows, the legacy single opening_time/closing_time fields, and
the is_24_hours flag -- into a WeeklyHours object that answers the two
questions the itinerary scorer and scheduler need: "is this place open at
this exact minute?" and "how many minutes of a candidate arrival window
does it actually cover?"

This is the implementation of the spec in test_hours.py -- read that file's
module docstring for the full behavioural contract. Pure module: no DB
session, no main.py import, no third-party imports. It takes plain
dicts/strings in and returns plain values out, which is what lets it be
unit-tested without booting the app.

Weekday numbering matches the convention used throughout the itinerary
pipeline: 0 = Monday .. 6 = Sunday.
"""

from __future__ import annotations

from dataclasses import dataclass

MINUTES_PER_DAY = 24 * 60


def _parse_hhmm(value: str | None) -> int | None:
    """Parse an "HH:MM" string into a 0..1439 minute-of-day.

    Returns None for missing input AND for anything malformed. A place with
    garbage hours in the DB must read as "unknown" rather than crash the
    whole itinerary build over one bad string, so this never raises.
    """
    if not value or not isinstance(value, str):
        return None
    parts = value.strip().split(":")
    if len(parts) != 2:
        return None
    try:
        hour = int(parts[0])
        minute = int(parts[1])
    except ValueError:
        return None
    if not (0 <= hour <= 23 and 0 <= minute <= 59):
        return None
    return hour * 60 + minute


@dataclass
class _DayRow:
    """One weekday's resolved opens/closes, already parsed to minutes."""

    opens: int | None
    closes: int | None
    closed: bool

    @property
    def usable(self) -> bool:
        # A row only describes a real window when it isn't explicitly closed
        # and both ends parsed cleanly. Anything else contributes no open time
        # (a bad "opens" string reads as "no data for this side", not a crash).
        return not self.closed and self.opens is not None and self.closes is not None

    @property
    def is_overnight(self) -> bool:
        # closes <= opens means the window crosses midnight (22:00-02:00),
        # spilling into the following weekday. closes == opens is treated the
        # same way -- a zero-length same-day window is meaningless, and the
        # "open every minute" case is already covered by the is_24_hours flag.
        return self.usable and self.closes <= self.opens


class WeeklyHours:
    """Resolved weekly opening hours for one place, queryable by minute."""

    def __init__(
        self,
        rows: dict[int, _DayRow],
        is_24_hours: bool,
        last_admission_minutes: int | None,
        hours_known: bool,
    ) -> None:
        self._rows = rows
        self._is_24_hours = is_24_hours
        self._last_admission_minutes = last_admission_minutes or 0
        self.hours_known = hours_known

    def _effective_close(self, closes: int) -> int:
        # last_admission shifts the "still open" boundary earlier -- it is a
        # last-ENTRY cutoff, not a last-exit one, so only the closing edge moves.
        return closes - self._last_admission_minutes

    def _intervals_for_weekday(self, weekday: int) -> list[tuple[int, int]]:
        """Open [start, end) minute ranges for `weekday`, end exclusive.

        Combines `weekday`'s own row with any spillover from the PREVIOUS
        weekday's overnight window. Returns a single whole-day interval for
        the two "everything is open" cases -- is_24_hours, and hours_known
        being False (missing data reads as open; see test_hours.py for why
        that's deliberate, not an oversight).
        """
        if self._is_24_hours or not self.hours_known:
            return [(0, MINUTES_PER_DAY)]

        weekday = weekday % 7
        prev_weekday = (weekday - 1) % 7
        intervals: list[tuple[int, int]] = []

        own = self._rows.get(weekday)
        if own is not None and own.usable:
            if own.is_overnight:
                # Measure the cutoff in continuous minutes from this day's
                # midnight, because for an overnight window it can land on
                # either side of midnight: a 22:00-02:00 bar with a 3h last
                # admission shuts its doors at 23:00, still on its own day.
                # Capping at MINUTES_PER_DAY unconditionally would ignore that
                # and keep sending people at 23:59.
                end = own.closes + MINUTES_PER_DAY - self._last_admission_minutes
                if end > own.opens:
                    intervals.append((own.opens, min(end, MINUTES_PER_DAY)))
            else:
                end = self._effective_close(own.closes)
                if end > own.opens:
                    intervals.append((own.opens, min(end, MINUTES_PER_DAY)))

        prev = self._rows.get(prev_weekday)
        if prev is not None and prev.usable and prev.is_overnight:
            end = self._effective_close(prev.closes)
            if end > 0:
                intervals.append((0, min(end, MINUTES_PER_DAY)))

        return intervals

    def is_open_at(self, weekday: int, minute_of_day: int) -> bool:
        return any(start <= minute_of_day < end for start, end in self._intervals_for_weekday(weekday))

    def open_minutes_in_window(self, weekday: int, window_start_minute: int, window_end_minute: int) -> int:
        """Open minutes inside [start, end) on `weekday`.

        `window_end_minute` may run past MINUTES_PER_DAY — an arrival window
        is allowed to cross midnight, and the overflow is measured against the
        following weekday. Dropping it would silently under-report how long a
        place is open and quietly mis-score it.
        """
        total = self._overlap_on(weekday, window_start_minute,
                                 min(window_end_minute, MINUTES_PER_DAY))
        if window_end_minute > MINUTES_PER_DAY:
            total += self._overlap_on((weekday + 1) % 7, 0,
                                      window_end_minute - MINUTES_PER_DAY)
        return total

    def _overlap_on(self, weekday: int, start_minute: int, end_minute: int) -> int:
        total = 0
        for start, end in self._intervals_for_weekday(weekday):
            overlap = min(end, end_minute) - max(start, start_minute)
            if overlap > 0:
                total += overlap
        return total


def _hhmm(minutes: int) -> str:
    return f"{minutes // 60:02d}:{minutes % 60:02d}"


def resolve_week(
    weekday_rows: list[dict],
    opening_time: str | None,
    closing_time: str | None,
    is_24_hours: bool,
) -> list[dict]:
    """Each weekday's hours as a traveller should read them, Monday first.

    The one rule for both the spot card and the planner (owner, 2026-11-11):

    1. is_24_hours: every day is "all_day" (it beats every row, as before).
    2. A row marked closed: "closed".
    3. A row with both ends: "open" with that window, overnight ones included.
    4. Anything else -- no row, a blank row, half a window -- takes the
       place's usual opening_time/closing_time. With no usual hours either,
       the day is "unlisted": unknown, never claimed to be closed.

    Returns seven {"weekday", "kind", "opens", "closes"} dicts; opens and
    closes are normalised "HH:MM" for an "open" day and None otherwise.
    """
    usual_opens = _parse_hhmm(opening_time)
    usual_closes = _parse_hhmm(closing_time)
    usual = usual_opens is not None and usual_closes is not None

    rows: dict[int, _DayRow] = {}
    for raw in weekday_rows:
        try:
            weekday = raw.get("weekday")
        except AttributeError:
            continue  # not dict-like -- skip rather than raise
        if not isinstance(weekday, int) or isinstance(weekday, bool) or not (0 <= weekday <= 6):
            continue  # malformed row -- skip rather than raise
        rows[weekday] = _DayRow(
            opens=_parse_hhmm(raw.get("opens")),
            closes=_parse_hhmm(raw.get("closes")),
            closed=bool(raw.get("closed")),
        )

    week = []
    for weekday in range(7):
        row = rows.get(weekday)
        if is_24_hours:
            day = ("all_day", None, None)
        elif row is not None and row.closed:
            day = ("closed", None, None)
        elif row is not None and row.usable:
            day = ("open", _hhmm(row.opens), _hhmm(row.closes))
        elif usual:
            day = ("open", _hhmm(usual_opens), _hhmm(usual_closes))
        else:
            day = ("unlisted", None, None)
        week.append({"weekday": weekday, "kind": day[0], "opens": day[1], "closes": day[2]})
    return week


def build_weekly_hours(
    weekday_rows: list[dict],
    opening_time: str | None,
    closing_time: str | None,
    is_24_hours: bool,
    last_admission_minutes: int | None,
) -> WeeklyHours:
    """Build a WeeklyHours from the raw shapes main.py hands over.

    Each day comes from resolve_week, the same rule the spot card shows: a
    day's own row, else the usual opening_time/closing_time pair. A day with
    neither ("unlisted") gets no window, so the planner sends nobody then,
    as before; a place with nothing on record at all is still "unknown"
    (hours_known=False) and reads as open.
    """
    rows: dict[int, _DayRow] = {}
    for day in resolve_week(weekday_rows, opening_time, closing_time, is_24_hours):
        if day["kind"] == "open":
            rows[day["weekday"]] = _DayRow(
                opens=_parse_hhmm(day["opens"]),
                closes=_parse_hhmm(day["closes"]),
                closed=False,
            )
        elif day["kind"] == "closed":
            rows[day["weekday"]] = _DayRow(opens=None, closes=None, closed=True)

    # "Known" reflects whether anything is on record at all, independent of
    # whether it parsed cleanly -- a garbled string is still a place someone
    # tried to set hours for, distinct from a place nobody touched.
    hours_known = bool(is_24_hours or weekday_rows or opening_time is not None or closing_time is not None)

    return WeeklyHours(
        rows=rows,
        is_24_hours=is_24_hours,
        last_admission_minutes=last_admission_minutes,
        hours_known=hours_known,
    )
