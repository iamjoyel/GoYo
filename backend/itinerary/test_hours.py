"""Spec for itinerary/hours.py -- weekly opening hours (Task A2, RED).

This module does not implement anything; it is the executable spec that
itinerary/hours.py must satisfy. It is written and run BEFORE hours.py
exists, so collecting it currently fails on import -- that failure is the
expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/hours.py must expose

    build_weekly_hours(weekday_rows, opening_time, closing_time,
                        is_24_hours, last_admission_minutes) -> WeeklyHours

        weekday_rows: list of dict-likes, one per configured weekday of the
            new `place_hours` table, each with keys:
                "weekday" -- int, 0=Monday .. 6=Sunday
                "opens"   -- "HH:MM" string, or None
                "closes"  -- "HH:MM" string, or None
                "closed"  -- bool, explicitly closed that day
            May be empty (no per-weekday data at all).
        opening_time / closing_time: the LEGACY single-window fallback
            fields on place ("HH:MM" strings or None). Only used when
            weekday_rows is empty; when used, they apply to all seven days.
        is_24_hours: bool. Place is open every minute of every day. Wins
            over weekday_rows and the legacy fallback.
        last_admission_minutes: int or None. Shifts the effective closing
            time this many minutes earlier -- last entry, not last exit.

    WeeklyHours.hours_known -> bool
        False only when NOTHING is on record at all: weekday_rows is empty,
        opening_time/closing_time are both None, and is_24_hours is False.
        True the moment any of weekday_rows / legacy times / is_24_hours
        carries real data (including a day explicitly marked closed).

    WeeklyHours.is_open_at(weekday, minute_of_day) -> bool
        weekday: 0=Monday .. 6=Sunday. minute_of_day: 0..1439.
        The closing time is EXCLUSIVE -- a place open until 17:00 is CLOSED
        at 17:00, not open. Windows that cross midnight (e.g. 22:00-02:00)
        are handled by combining the current day's own row with the
        spillover of the PREVIOUS day's overnight row. A weekday with no
        row at all (while other weekdays do have rows) is treated as
        closed, not unknown -- unknown only applies when hours_known is
        False globally (see below).
        When hours_known is False, is_open_at ALWAYS returns True. This is
        load-bearing, not an oversight -- see the dedicated test below for
        why.

    WeeklyHours.open_minutes_in_window(weekday, window_start_minute,
                                        window_end_minute) -> int
        Minutes of [window_start_minute, window_end_minute) during which
        the place is open on the given weekday, honouring
        last_admission_minutes. Used later by the itinerary scorer to
        prefer places that are actually open for a large fraction of the
        traveller's likely arrival window.
--------------------------------------------------------------------------
"""

import pytest

# This import is the RED failure: itinerary/hours.py does not exist yet.
from itinerary.hours import build_weekly_hours, resolve_week


MONDAY, TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY = range(7)


@pytest.fixture
def office_hours():
    # Mon-Fri 09:00-17:00, closed Saturday and Sunday. Shared by the
    # boundary test and the overlap tests, since both exercise the same
    # everyday-office-hours shape.
    return build_weekly_hours(
        weekday_rows=[
            {"weekday": d, "opens": "09:00", "closes": "17:00", "closed": False}
            for d in (MONDAY, TUESDAY, WEDNESDAY, THURSDAY, FRIDAY)
        ]
        + [
            {"weekday": SATURDAY, "opens": None, "closes": None, "closed": True},
            {"weekday": SUNDAY, "opens": None, "closes": None, "closed": True},
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )


def test_weekday_hours_and_exclusive_closing_boundary(office_hours):
    assert office_hours.hours_known is True

    # Open through the day, right up to (but not including) closing time.
    assert office_hours.is_open_at(MONDAY, 9 * 60) is True
    assert office_hours.is_open_at(MONDAY, 16 * 60 + 59) is True

    # A closing time is exclusive -- arriving exactly as it shuts is not open.
    assert office_hours.is_open_at(MONDAY, 17 * 60) is False

    # Before opening.
    assert office_hours.is_open_at(MONDAY, 8 * 60 + 59) is False

    # Closed all day Saturday, at open, midday and just before midnight.
    assert office_hours.is_open_at(SATURDAY, 0) is False
    assert office_hours.is_open_at(SATURDAY, 12 * 60) is False
    assert office_hours.is_open_at(SATURDAY, 23 * 60 + 59) is False


def test_midnight_spanning_hours_carry_into_the_following_weekday():
    # A bar open 22:00-02:00 on Friday nights only.
    weekly = build_weekly_hours(
        weekday_rows=[
            {"weekday": FRIDAY, "opens": "22:00", "closes": "02:00", "closed": False},
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )

    # Open late on its own day.
    assert weekly.is_open_at(FRIDAY, 23 * 60 + 30) is True

    # Still open past midnight -- this is Saturday, the FOLLOWING weekday,
    # carrying the spillover of Friday's overnight window.
    assert weekly.is_open_at(SATURDAY, 0 * 60 + 30) is True

    # Well past the 02:00 close, on the spillover day.
    assert weekly.is_open_at(SATURDAY, 3 * 60) is False

    # Not open yet, before the 22:00 start, on the bar's own day.
    assert weekly.is_open_at(FRIDAY, 21 * 60) is False


def test_24_hour_place_is_open_at_every_minute_regardless_of_other_fields():
    # is_24_hours must win even though weekday_rows and the legacy fields
    # say something that would otherwise mean "closed".
    weekly = build_weekly_hours(
        weekday_rows=[
            {"weekday": MONDAY, "opens": None, "closes": None, "closed": True},
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=True,
        last_admission_minutes=None,
    )

    for weekday in range(7):
        for minute in (0, 1, 12 * 60, 23 * 60 + 59):
            assert weekly.is_open_at(weekday, minute) is True


def test_legacy_single_window_fallback_applies_to_every_day():
    # No weekday_rows at all -- falls back to the old single opening/closing
    # window that pre-dates the place_hours table, applied to all 7 days.
    weekly = build_weekly_hours(
        weekday_rows=[],
        opening_time="10:00",
        closing_time="18:00",
        is_24_hours=False,
        last_admission_minutes=None,
    )

    assert weekly.hours_known is True
    for weekday in range(7):
        assert weekly.is_open_at(weekday, 10 * 60) is True
        assert weekly.is_open_at(weekday, 17 * 60 + 59) is True
        assert weekly.is_open_at(weekday, 18 * 60) is False
        assert weekly.is_open_at(weekday, 9 * 60 + 59) is False


def test_unknown_hours_are_schedulable_not_treated_as_closed():
    # No weekday_rows, no legacy times, not 24h -- genuinely no data.
    weekly = build_weekly_hours(
        weekday_rows=[],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )

    assert weekly.hours_known is False

    # Load-bearing, not an oversight: most GoYo places have no hours filled
    # in yet. If missing hours were reported as "closed", the itinerary
    # planner would refuse to schedule a stop at almost every place, and
    # itineraries would come back nearly empty. Missing data must read as
    # "open" (i.e. schedulable) -- callers that care about the difference
    # use hours_known to distinguish "confirmed open" from "unconfirmed".
    for weekday in range(7):
        for minute in (0, 12 * 60, 23 * 60 + 59):
            assert weekly.is_open_at(weekday, minute) is True


def test_last_admission_shifts_effective_closing_time_earlier():
    # 09:00-17:00 with a 30-minute last-admission cutoff: the doors are
    # still open until 17:00, but nobody may be admitted after 16:30.
    weekly = build_weekly_hours(
        weekday_rows=[],
        opening_time="09:00",
        closing_time="17:00",
        is_24_hours=False,
        last_admission_minutes=30,
    )

    assert weekly.is_open_at(MONDAY, 16 * 60 + 29) is True
    assert weekly.is_open_at(MONDAY, 16 * 60 + 30) is False


def test_open_minutes_in_window_reports_partial_overlap(office_hours):
    # Arrival window 08:00-12:00 against 09:00-17:00 opening hours: only the
    # 09:00-12:00 portion (180 minutes) is actually open.
    overlap = office_hours.open_minutes_in_window(MONDAY, 8 * 60, 12 * 60)
    assert overlap == 180


def test_open_minutes_in_window_is_zero_on_a_fully_closed_day(office_hours):
    overlap = office_hours.open_minutes_in_window(SATURDAY, 8 * 60, 12 * 60)
    assert overlap == 0


def test_open_minutes_in_window_returns_the_whole_window_when_fully_open(office_hours):
    # 10:00-11:00 sits entirely inside the 09:00-17:00 opening hours, so the
    # whole 60-minute window counts as overlap.
    overlap = office_hours.open_minutes_in_window(MONDAY, 10 * 60, 11 * 60)
    assert overlap == 60


# ── Cases added after code review found gaps ────────────────────────────────

def test_last_admission_applies_to_an_overnight_window_before_midnight():
    # A bar open 22:00-02:00 with a 3-hour last-admission cutoff closes its
    # doors at 23:00 -- three hours before the real 02:00 close, which lands
    # BEFORE midnight and therefore on the venue's own weekday. The first
    # implementation only ever applied the cutoff to the post-midnight half,
    # so it would happily send a traveller at 23:59 to a door shut at 23:00.
    weekly = build_weekly_hours(
        weekday_rows=[
            {"weekday": FRIDAY, "opens": "22:00", "closes": "02:00", "closed": False},
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=180,
    )

    assert weekly.is_open_at(FRIDAY, 22 * 60) is True
    assert weekly.is_open_at(FRIDAY, 22 * 60 + 59) is True
    assert weekly.is_open_at(FRIDAY, 23 * 60) is False       # exactly the cutoff
    assert weekly.is_open_at(FRIDAY, 23 * 60 + 30) is False
    # The cutoff already bit before midnight, so nothing spills into Saturday.
    assert weekly.is_open_at(SATURDAY, 30) is False


def test_last_admission_still_bites_after_midnight_when_the_cutoff_lands_there():
    # Same window, but a 30-minute cutoff lands at 01:30 -- after midnight, so
    # the venue is open all evening and shuts early on the following day.
    weekly = build_weekly_hours(
        weekday_rows=[
            {"weekday": FRIDAY, "opens": "22:00", "closes": "02:00", "closed": False},
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=30,
    )

    assert weekly.is_open_at(FRIDAY, 23 * 60 + 59) is True
    assert weekly.is_open_at(SATURDAY, 60) is True           # 01:00
    assert weekly.is_open_at(SATURDAY, 90) is False          # 01:30 cutoff
    assert weekly.is_open_at(SATURDAY, 2 * 60) is False


def test_open_minutes_counts_a_window_that_runs_past_midnight(office_hours):
    # Arrival windows are allowed to run past the end of the day: minutes
    # beyond 1440 belong to the NEXT weekday. Silently dropping them would
    # under-report how long a place is open and quietly mis-score it.
    weekly = build_weekly_hours(
        weekday_rows=[
            {"weekday": FRIDAY, "opens": "22:00", "closes": "02:00", "closed": False},
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )

    # 23:00 Friday → 01:00 Saturday: one hour before midnight, one after.
    assert weekly.open_minutes_in_window(FRIDAY, 23 * 60, 25 * 60) == 120
    # An office closed at 17:00 contributes nothing after midnight.
    assert office_hours.open_minutes_in_window(FRIDAY, 23 * 60, 25 * 60) == 0


def test_equal_open_and_close_reads_as_open_round_the_clock():
    # 09:00-09:00 is a full 24 hours starting at 09:00, not a zero-length
    # window. Pinned because it is genuinely ambiguous input and the code
    # must not drift between readings.
    weekly = build_weekly_hours(
        weekday_rows=[
            {"weekday": d, "opens": "09:00", "closes": "09:00", "closed": False}
            for d in range(7)
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )

    for weekday in range(7):
        for minute in (0, 9 * 60, 12 * 60, 23 * 60 + 59):
            assert weekly.is_open_at(weekday, minute) is True


def test_a_weekday_with_no_row_is_closed_when_other_days_have_rows():
    # Distinct from the globally-unknown case: once ANY weekday is on record,
    # a day without a row is a day the place does not open -- not a day we
    # know nothing about.
    weekly = build_weekly_hours(
        weekday_rows=[
            {"weekday": MONDAY, "opens": "09:00", "closes": "17:00", "closed": False},
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )

    assert weekly.hours_known is True
    assert weekly.is_open_at(MONDAY, 10 * 60) is True
    for weekday in (TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY):
        assert weekly.is_open_at(weekday, 10 * 60) is False


# -- Owner's rule, 2026-11-11: a day left blank uses the usual hours ------------
#
# The admin can set per-day hours for some days and leave others blank. A blank
# day -- no row, or a row with neither "closed" nor a full window -- takes the
# place's usual opening/closing time. Only when there are no usual hours either
# is the day unlisted: shown as "Hours not listed", and, for the planner, still
# not a day it will send anyone (as before).


def _week(**kwargs):
    defaults = dict(weekday_rows=[], opening_time=None, closing_time=None, is_24_hours=False)
    defaults.update(kwargs)
    return resolve_week(**defaults)


def test_resolve_week_always_returns_seven_days_in_order():
    week = _week()
    assert [d["weekday"] for d in week] == list(range(7))


def test_resolve_week_with_nothing_on_record_is_unlisted_every_day():
    assert {d["kind"] for d in _week()} == {"unlisted"}


def test_resolve_week_uses_the_usual_hours_when_there_are_no_rows():
    week = _week(opening_time="10:00", closing_time="18:00")
    assert all(d == {"weekday": d["weekday"], "kind": "open", "opens": "10:00", "closes": "18:00"}
               for d in week)


def test_resolve_week_a_closed_row_is_closed_and_a_full_row_wins():
    week = _week(
        weekday_rows=[
            {"weekday": MONDAY, "opens": None, "closes": None, "closed": True},
            {"weekday": WEDNESDAY, "opens": "10:00", "closes": "14:00", "closed": False},
        ],
        opening_time="09:00", closing_time="17:00",
    )
    assert week[MONDAY]["kind"] == "closed"
    assert (week[WEDNESDAY]["opens"], week[WEDNESDAY]["closes"]) == ("10:00", "14:00")


def test_resolve_week_a_blank_day_takes_the_usual_hours():
    week = _week(
        weekday_rows=[
            {"weekday": MONDAY, "opens": None, "closes": None, "closed": True},
            # A blank row, as the admin editor saves an untouched day.
            {"weekday": TUESDAY, "opens": None, "closes": None, "closed": False},
            # Half a window is not a window.
            {"weekday": THURSDAY, "opens": "11:00", "closes": None, "closed": False},
        ],
        opening_time="09:00", closing_time="17:00",
    )
    for day in (TUESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY):  # blank, half, no row
        assert week[day] == {"weekday": day, "kind": "open", "opens": "09:00", "closes": "17:00"}


def test_resolve_week_a_blank_day_with_no_usual_hours_is_unlisted_not_closed():
    week = _week(weekday_rows=[
        {"weekday": MONDAY, "opens": "09:00", "closes": "17:00", "closed": False},
    ])
    assert week[MONDAY]["kind"] == "open"
    assert {week[d]["kind"] for d in range(1, 7)} == {"unlisted"}


def test_resolve_week_keeps_an_overnight_window_as_entered():
    week = _week(weekday_rows=[
        {"weekday": FRIDAY, "opens": "22:00", "closes": "02:00", "closed": False},
    ])
    assert (week[FRIDAY]["opens"], week[FRIDAY]["closes"]) == ("22:00", "02:00")


def test_resolve_week_24_hours_wins_every_day():
    # The existing contract (test_24_hour_place_is_open_at_every_minute...):
    # is_24_hours beats any row, the closed ones included.
    week = _week(
        weekday_rows=[{"weekday": MONDAY, "opens": None, "closes": None, "closed": True}],
        is_24_hours=True,
    )
    assert {d["kind"] for d in week} == {"all_day"}


def test_resolve_week_ignores_a_garbled_usual_time():
    week = _week(opening_time="9am", closing_time="17:00")
    assert {d["kind"] for d in week} == {"unlisted"}


def test_planner_opens_a_blank_day_on_the_usual_hours():
    # Before 2026-11-11 a day the admin left blank was CLOSED to the planner
    # whenever any other day had a row, even with usual hours on record.
    weekly = build_weekly_hours(
        weekday_rows=[
            {"weekday": MONDAY, "opens": None, "closes": None, "closed": True},
            {"weekday": TUESDAY, "opens": None, "closes": None, "closed": False},
        ],
        opening_time="09:00",
        closing_time="17:00",
        is_24_hours=False,
        last_admission_minutes=None,
    )
    assert weekly.is_open_at(MONDAY, 10 * 60) is False
    assert weekly.is_open_at(TUESDAY, 10 * 60) is True      # blank row
    assert weekly.is_open_at(WEDNESDAY, 10 * 60) is True    # no row
    assert weekly.is_open_at(WEDNESDAY, 17 * 60) is False
