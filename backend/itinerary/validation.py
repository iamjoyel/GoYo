"""Check one already-built Day against the real world (Task C8).

scheduling.py turns an ordered stop list into real clock times; it never
looks back at what it produced. This module is that look-back: walk a
built Day's legs and report every place they disagree with reality --
a spot visited while its doors are shut, a leg that overruns the day's
touring window, a scheduling bug that let time run backwards, more spots
crammed in than the traveller's pace allows.

VALIDATION NEVER REPAIRS AND NEVER RAISES. It only reports. Deciding what
to do about a violation -- drop the stop, push it to another day, warn
the traveller and move on -- is repair.py's job (a later task), and it
needs a complete list of everything that's wrong to make that call. A
validator that raises on the first bad leg would leave repair with
nothing to work from; a validator that mutates the Day while inspecting
it would make its own findings unreliable. So every check here degrades
to an entry in the returned list, never an exception, and `day` is read
only, never written.

Violation vocabulary (the "kind" field repair.py will branch on):

    closed_on_arrival       hard  -- a 'spot' leg arrives while shut.
    hours_unverified        soft  -- hours aren't on record (or the
                                      place_id has no entry at all) so
                                      "closed" could not be checked either
                                      way; worth a human glancing at it,
                                      not worth blocking on.
    closes_before_departure hard  -- arrival was fine, but closing time
                                      falls before the visit's scheduled
                                      departure.
    outside_window           hard -- a leg starts before the day's window
                                      opens, or ends after it closes.
    late_return              soft -- the day's closing journey home overruns
                                      the window. scheduling.py guarantees the
                                      day always makes it back, so this is
                                      information, not a defect: repair.py
                                      cannot act on it either way, because the
                                      leg carries no place_id to move or drop.
    time_reversal             hard -- a leg arrives before the previous
                                      leg departed. scheduling.py should
                                      never produce this; catching it here
                                      is what turns a silent scheduling
                                      regression into a visible one.
    pace_exceeded            soft -- more 'spot' legs than pace_limit.
    malformed_leg_time       soft -- a leg's arrival/departure could not
                                      be parsed as "HH:MM"; that leg's
                                      hours/window/reversal checks are
                                      skipped (there is no reliable clock
                                      to check them against), but nothing
                                      raises.
    malformed_window          soft -- `window` itself did not parse;
                                      every leg's outside_window check is
                                      skipped for the rest of this call.

NOT checked here: whether every TripRequirements.must_see_id shows up
somewhere in this Day. A must-see absent from THIS day may well be
scheduled on a different day of the trip -- only something that can see
the whole Plan (every day at once) can tell "missing entirely" apart from
"scheduled elsewhere", so that check belongs at the Plan level, not here.
Adding it to this function would produce false positives on the first day
of any multi-day trip with several must-sees spread across the itinerary.

Pure module: no DB session, no main.py import, no third-party imports.
Standard library plus the sibling `types` module. hours_by_place_id's
values are duck-typed as hours.WeeklyHours (is_open_at /
open_minutes_in_window / hours_known), the same approach filtering.py
already takes, so this module has no compile-time dependency on hours.py.
"""

from __future__ import annotations

from .types import Day, Leg, TripRequirements

MINUTES_PER_DAY = 24 * 60

_HARD = "hard"
_SOFT = "soft"


def validate_day(
    day: Day,
    weekday: int,
    window: tuple[str, str],
    requirements: TripRequirements,
    hours_by_place_id: dict[int, object],
    pace_limit: int | None = None,
) -> list[dict]:
    """Return every way `day` disagrees with reality. Never raises, never
    mutates `day` -- see the module docstring for why."""
    violations: list[dict] = []

    window_start_min = _parse_hhmm(window[0]) if window is not None and len(window) > 0 else None
    window_end_min = _parse_hhmm(window[1]) if window is not None and len(window) > 1 else None
    window_ok = window_start_min is not None and window_end_min is not None
    if not window_ok:
        violations.append(_violation(
            "malformed_window", None,
            f"day window {window!r} could not be parsed as an (HH:MM, HH:MM) pair -- "
            "outside-window checks skipped for this day", _SOFT,
        ))

    prev_departure_min: int | None = None
    spot_count = 0

    for index, leg in enumerate(day.legs):
        arrival_min = _parse_hhmm(leg.arrival_hhmm)
        departure_min = _parse_hhmm(leg.departure_hhmm)

        if arrival_min is None or departure_min is None:
            violations.append(_violation(
                "malformed_leg_time", leg.place_id,
                f"leg {leg.name!r} ({leg.kind}) has an unparsable time "
                f"({leg.arrival_hhmm!r} -> {leg.departure_hhmm!r}); its hours/window/"
                "ordering checks were skipped", _SOFT,
            ))
            # No reliable clock for this leg -- don't compare the NEXT leg's
            # arrival against this one's departure either, or a bogus
            # "backwards" reading would follow straight from bad input.
            prev_departure_min = None
            continue

        if leg.kind == "spot":
            spot_count += 1
            violations.extend(_check_hours(leg, weekday, arrival_min, departure_min, hours_by_place_id))

        if window_ok and (arrival_min < window_start_min or departure_min > window_end_min):
            # The journey home is allowed to overrun: scheduling.py guarantees
            # the day always makes it back, even when that lands after the
            # window closes. Reporting that as HARD asked repair.py to fix
            # something it structurally cannot -- the leg carries no place_id,
            # so there is no stop to move, shorten or drop -- and the day was
            # left permanently invalid. It is real information for the
            # traveller ("you get back late"), so it is reported, softly.
            is_closing_leg = index >= len(day.legs) - 2 and leg.place_id is None
            violations.append(_violation(
                "late_return" if is_closing_leg else "outside_window", leg.place_id,
                f"leg {leg.name!r} runs {leg.arrival_hhmm}-{leg.departure_hhmm}, outside "
                f"the day's {window[0]}-{window[1]} window",
                _SOFT if is_closing_leg else _HARD,
            ))

        if prev_departure_min is not None and arrival_min < prev_departure_min:
            violations.append(_violation(
                "time_reversal", leg.place_id,
                f"leg {leg.name!r} arrives at {leg.arrival_hhmm}, before the previous "
                f"leg departed at {_format_hhmm(prev_departure_min)} -- scheduling "
                "produced an impossible timeline", _HARD,
            ))

        prev_departure_min = departure_min

    if pace_limit is not None and spot_count > pace_limit:
        violations.append(_violation(
            "pace_exceeded", None,
            f"{spot_count} spot visits scheduled, exceeding the requested pace limit "
            f"of {pace_limit}", _SOFT,
        ))

    return violations


# --------------------------------------------------------------------------
# checks 1-3: opening hours
# --------------------------------------------------------------------------

def _check_hours(
    leg: Leg, weekday: int, arrival_min: int, departure_min: int, hours_by_place_id: dict[int, object]
) -> list[dict]:
    """closed_on_arrival / hours_unverified / closes_before_departure for
    one 'spot' leg. Isolated from validate_day's main loop because it is
    the one check that needs to duck-type into an externally-supplied
    hours object, which can be absent or malformed on its own."""
    place_id = leg.place_id
    hours = hours_by_place_id.get(place_id) if place_id is not None else None

    is_open_at = getattr(hours, "is_open_at", None)
    open_minutes_in_window = getattr(hours, "open_minutes_in_window", None)
    hours_known = bool(getattr(hours, "hours_known", False))

    # Unknown hours -- either nothing on record (hours_known is False) or
    # no entry for this place_id at all -- must never read as "closed".
    # Most GoYo places have no hours filled in; that is the normal case,
    # not an error, so it gets its own soft, honest label rather than
    # being silently treated as either open or shut.
    if hours is None or not hours_known or not callable(is_open_at) or not callable(open_minutes_in_window):
        return [_violation(
            "hours_unverified", place_id,
            f"no verified hours on record for {leg.name!r} -- arrival and closing "
            "time could not be checked", _SOFT,
        )]

    arrival_weekday, arrival_minute_of_day = _shift_weekday(weekday, arrival_min)

    if not is_open_at(arrival_weekday, arrival_minute_of_day):
        return [_violation(
            "closed_on_arrival", place_id,
            f"{leg.name!r} is closed at arrival ({leg.arrival_hhmm})", _HARD,
        )]

    duration = departure_min - arrival_min
    if duration <= 0:
        return []  # nothing to overrun -- a zero/negative-length visit has no "still there" moment

    open_minutes = open_minutes_in_window(arrival_weekday, arrival_minute_of_day, arrival_minute_of_day + duration)
    if open_minutes < duration:
        return [_violation(
            "closes_before_departure", place_id,
            f"{leg.name!r} closes before the visit ends -- only {open_minutes} of "
            f"{duration} scheduled minutes fall within opening hours", _HARD,
        )]

    return []


def _shift_weekday(weekday: int, minute_of_day_raw: int) -> tuple[int, int]:
    """Roll a possibly->24h-or-beyond leg time (scheduling.py's
    _format_hhmm deliberately never wraps at midnight -- see its
    docstring) back onto a 0..1439 minute-of-day plus the weekday it
    actually falls on, so hours checks stay correct for a leg that spills
    past midnight rather than silently checking the wrong day."""
    day_offset, minute_of_day = divmod(minute_of_day_raw, MINUTES_PER_DAY)
    return (weekday + day_offset) % 7, minute_of_day


# --------------------------------------------------------------------------
# shared helpers
# --------------------------------------------------------------------------

def _violation(kind: str, place_id: int | None, detail: str, severity: str) -> dict:
    return {"kind": kind, "place_id": place_id, "detail": detail, "severity": severity}


def _parse_hhmm(value: object) -> int | None:
    """Parse an "HH:MM" string into a minute-of-day, or None for anything
    missing or malformed. Never raises -- a garbled or absent leg time
    must read as "can't check this", not crash the whole validation pass.

    Unlike hours.py's own _parse_hhmm this does NOT cap hour at 23:
    scheduling.py's _format_hhmm deliberately produces unwrapped values
    like "24:15" for a day that runs past midnight (see its docstring),
    and those are real, well-formed leg times here, not malformed input.
    """
    if not isinstance(value, str) or not value:
        return None
    parts = value.strip().split(":")
    if len(parts) != 2:
        return None
    try:
        hour = int(parts[0])
        minute = int(parts[1])
    except ValueError:
        return None
    if hour < 0 or not (0 <= minute <= 59):
        return None
    return hour * 60 + minute


def _format_hhmm(minute_of_day: int) -> str:
    hour, minute = divmod(minute_of_day, 60)
    return f"{hour:02d}:{minute:02d}"
