"""What a shared trip carries: the copy made at the moment of sharing.

The copy is built from the fields named in this file and from nothing else.
No dict that came in is ever passed on or trimmed, so a field added to the
planner tomorrow stays private until somebody writes it down here.

Both plan shapes are read, because travellers still have trips saved in the
first one: the planner's own (`kind`, `lat`, `arrival_hhmm`) and the older
engine's, which the app also uses whenever it saves a trip (`type`,
`latitude`, `arrival_time`). The copy is always in the planner's.

Everything here comes from a phone, so none of it is trusted. A trip that is
not one is refused with TripError. A single value that cannot be right is left
out instead: a distance nobody measured must never read as zero.

Pure module: standard library only (see social/__init__.py).
"""

from __future__ import annotations

import json
import math
import re
import unicodedata
from dataclasses import dataclass
from datetime import date
from typing import Optional

from .groups import as_read

MAX_DAYS = 30
MAX_LEGS = 60
MAX_BYTES = 512 * 1024      # the finished copy, as it is stored
STOPPED_KEPT_DAYS = 30      # after sharing stopped everywhere, for a report
TEXT_MAX = 200
_READ_MAX = TEXT_MAX * 2     # how much of a text is looked at before it is cut

KINDS = ("stay", "travel", "spot", "meal", "break", "free")

# The planner's own words (itinerary/requirements.py), copied because this
# package imports nothing outside itself. A test keeps the two the same.
TRAVEL_MODES = ("driving", "transit", "walking", "cycling")
PACES = ("relaxed", "balanced", "packed")
_MEALS = ("lunch", "dinner")

_MAX_ID = 2 ** 31 - 1       # what a Postgres integer column can look up
_MAX_OSM_ID = 2 ** 53       # past this a phone cannot hold the number exactly


class TripError(ValueError):
    """A trip that cannot be shared. The message may be shown to the sender."""


@dataclass(frozen=True)
class SharedTrip:
    plan: dict
    # The request a recipient's app can plan this trip again from, or None
    # when there is not one fit to share.
    payload: Optional[dict]
    # None when the trip does not say: never today's date, never a guess.
    start_date: Optional[str]
    end_date: Optional[str]
    # The spots in visiting order, once each. Photos and links are looked up
    # from these when the trip is opened, never stored in the copy.
    place_ids: tuple[int, ...]
    # Plan and request as JSON. Store this: it is what was measured.
    text: str


def spot_ids(plan) -> set[int]:
    """The place ids in a plan, for build_copy's `known`; or TripError."""
    return {found for _, legs in _days(plan) for _, leg in legs
            if (found := _whole(leg.get("place_id"), 1, _MAX_ID))}


def build_copy(plan, payload, *, include_stay, known=None, unfit=None) -> SharedTrip:
    """The part of a trip that may be shared, or TripError.

    `payload` is the request the plan was built from, None or empty when the
    phone has none. The stay is hidden unless `include_stay` is exactly True:
    a "false" that arrived as text must not show it.

    `known` is what GoYo has of its places today, {id: (name, lat, lon)}. The
    plan can be old, and whoever opens the trip is given the place as it is, so
    a hidden stay is looked for in both.

    `unfit` says of a name whether it must not be shown, and one that must not
    is left out. The trip is not refused for it: the phone fills the names in,
    and a real place can have one that a word check takes for something else."""
    days = _days(plan)
    if payload is None:
        payload = {}
    if not isinstance(payload, dict):
        raise TripError("The request behind this trip cannot be read.")
    stay = None if include_stay is True else _Stay(days, payload, known)

    dates = _dates(days)
    out_days = []
    for index, (day, legs) in enumerate(days):
        # Counted here: the older engine counted from 1, and a number from a
        # phone may be missing or used twice.
        out = {"day_index": index}
        if dates[index]:
            out["date"] = dates[index]
        theme = _text(day.get("theme"), stay)
        if theme:
            out["theme"] = theme
        out["legs"] = _legs(legs, stay)
        out_days.append(out)

    out_plan = {"schema_version": 2, "days": out_days}
    request = _request(payload, stay)
    summary = plan.get("summary")
    mode = (_mode(summary.get("travel_mode") if isinstance(summary, dict) else None)
            or _mode(payload.get("travel_mode")))
    if unfit:
        named = [(day, "theme") for day in out_days]
        named += [(leg, "name") for day in out_days for leg in day["legs"]]
        for holder, key in named:
            if key in holder and unfit(holder[key]):
                del holder[key]
        if request and unfit(request["area"]["name"]):
            request = None      # an area cannot do without its name
    hops = [leg for day in out_days for leg in day["legs"] if "mode" in leg]
    if mode == "walking" and any(hop["mode"] == "transit" for hop in hops):
        # The planner takes transit on a walking trip only for somebody who
        # cannot walk far, and that is theirs to tell. As a transit trip it
        # looks like anybody's: a short hop is timed as a walk there too.
        mode = "transit"
        for hop in hops:
            hop["mode"] = mode
        if request:
            request["travel_mode"] = mode
    if mode:
        # The planner's totals stay behind: they count the journeys to and
        # from the stay, so taking the visible ones away leaves the hidden.
        out_plan["summary"] = {"travel_mode": mode}

    text = json.dumps({"plan": out_plan, "payload": request},
                      ensure_ascii=False, allow_nan=False, separators=(",", ":"))
    if len(text.encode("utf-8")) > MAX_BYTES:
        raise TripError("This trip is too large to share.")
    return SharedTrip(
        plan=out_plan, payload=request, start_date=dates[0], end_date=dates[-1],
        place_ids=tuple(dict.fromkeys(
            leg["place_id"] for day in out_days for leg in day["legs"]
            if leg["kind"] == "spot" and "place_id" in leg)),
        text=text)


def reveals_stay(text, plan, payload) -> bool:
    """Whether a title typed for the trip names its stay. The app suggests
    "Trip · <the stay>", so a title needs this check when the stay is hidden.
    The arguments are those of build_copy, which must have accepted them."""
    return isinstance(text, str) and _Stay(_days(plan), payload or {}).in_text(_clean(text))


# --------------------------------------------------------------------------
# reading the plan
# --------------------------------------------------------------------------

def _days(plan) -> list[tuple[dict, list]]:
    """Every day with its (kind, leg) pairs. A day or leg that cannot be read
    refuses the whole trip: leaving it out would send a different trip from
    the one on the sender's screen, with nothing to say so."""
    days = plan.get("days") if isinstance(plan, dict) else None
    if not isinstance(days, list) or not days:
        raise TripError("This trip has no days to share.")
    if len(days) > MAX_DAYS:
        raise TripError(f"A shared trip can have up to {MAX_DAYS} days.")
    found = []
    for day in days:
        legs = day.get("legs") if isinstance(day, dict) else False
        if legs is None:
            legs = []
        if not isinstance(legs, list):
            raise TripError("A day of this trip cannot be read.")
        if len(legs) > MAX_LEGS:
            raise TripError(f"A day of a shared trip can have up to {MAX_LEGS} entries.")
        found.append((day, [(_kind(leg), leg) for leg in legs]))
    return found


def _kind(leg) -> str:
    """What a leg is. An unknown kind is refused, and so are two that differ:
    it might be where they are staying, under a name this version would show."""
    said = ([leg[key] for key in ("kind", "type") if leg.get(key) is not None]
            if isinstance(leg, dict) else [])
    if not said or said[0] not in KINDS or said[-1] != said[0]:
        raise TripError("Part of this trip cannot be read.")
    return said[0]


def _pick(leg: dict, *keys):
    """The first of these keys that holds anything: one name per plan shape."""
    return next((leg[key] for key in keys if leg.get(key) is not None), None)


def _dates(days) -> list[Optional[str]]:
    """Each day's date. Dates that repeat or run backwards are all dropped:
    one of them is wrong, and nothing says which."""
    dates = [_date(day.get("date")) for day, _ in days]
    known = [d for d in dates if d]
    if any(b <= a for a, b in zip(known, known[1:])):
        return [None] * len(dates)
    return dates


# --------------------------------------------------------------------------
# single values: the value, or None when it cannot be right
# --------------------------------------------------------------------------

def _number(value, low, high):
    """A bool is an int in Python, and is refused. NaN fails the comparison,
    and an integer too large for a float is compared exactly."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return value if low <= value <= high else None


def _whole(value, low, high) -> Optional[int]:
    return _number(value, low, high) if isinstance(value, int) else None


def _minutes(value) -> Optional[int]:
    found = _number(value, 0, 24 * 60)
    return None if found is None else round(found)


def _point(lat, lon) -> Optional[tuple]:
    """Half a position is none."""
    lat, lon = _number(lat, -90, 90), _number(lon, -180, 180)
    return None if lat is None or lon is None else (lat, lon)


def _word(value, allowed) -> Optional[str]:
    return value if isinstance(value, str) and value in allowed else None


def _mode(value) -> Optional[str]:
    # Builds up to 48 sent "bus" for public transit.
    return "transit" if value == "bus" else _word(value, TRAVEL_MODES)


def _clock(value) -> Optional[str]:
    if not isinstance(value, str) or not re.fullmatch(
            "([01]?[0-9]|2[0-3]):[0-5][0-9]", value):
        return None
    return value.zfill(5)


def _date(value) -> Optional[str]:
    if not isinstance(value, str) or not re.fullmatch(
            "[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
        return None
    try:
        date.fromisoformat(value)
    except ValueError:
        return None
    return value


def _clean(text: str) -> str:
    """Without control characters, marks that reverse the direction of text
    and lone surrogates, which the database cannot store. The two joiners
    stay: Malayalam spellings and family emoji need them."""
    return " ".join("".join(
        " " if ch.isspace() else ch for ch in text
        if ch.isspace() or ch in "\u200c\u200d"
        or unicodedata.category(ch) not in ("Cc", "Cf", "Cs")).split())


def _text(raw, stay: Optional[_Stay]) -> Optional[str]:
    """Text fit to show, or None: not text, nothing visible, or it gives away
    a hidden stay. Looked at before it is cut, so that the cut cannot leave
    half of the stay's name behind."""
    if not isinstance(raw, str):
        return None
    text = _clean(raw[:_READ_MAX])
    if not as_read(text).strip() or (stay and stay.in_text(text)):
        return None
    if len(text) > TEXT_MAX:
        text = text[:TEXT_MAX].rstrip(" \u200c\u200d")
    return text


# --------------------------------------------------------------------------
# legs
# --------------------------------------------------------------------------

# With the stay hidden, lengths are given to the nearest quarter of an hour.
_ROUND_MINUTES = 15


def _legs(legs, stay: Optional[_Stay]) -> list[dict]:
    if stay is None:
        return [_leg(kind, leg, None) for kind, leg in legs]
    at, way_there, near = _around(legs, stay)
    out = []
    for i, (kind, leg) in enumerate(legs):
        if kind == "stay" or i in way_there:
            out.append({"kind": kind})
            continue
        found = _leg(kind, leg, stay)
        drop = ()
        if i in at:
            drop = ("name", "lat", "lon", "place_id")
        elif i in near and kind == "travel":
            # Leaving the stay. The mode can say how near it is: a short hop
            # is switched to walking.
            drop = ("distance_km", "duration_minutes", "mode")
        elif i in near and kind != "spot":
            # Before the first journey the planner takes the nearest place to
            # eat to the stay, and the older engine had dinner at the stay
            # itself.
            drop = ("name", "lat", "lon", "place_id")
        out.append({key: value for key, value in found.items() if key not in drop})
    return out


def _leg(kind: str, leg: dict, stay: Optional[_Stay]) -> dict:
    """The fields of one leg that may be shared. This is the list.

    The hours go with a hidden stay. The first arrival less the start of the
    day is the journey from it, and from a few days of those anybody could
    find the building on a map. The start need not be sent for that: nine
    o'clock is a good guess."""
    found = {
        "kind": kind,
        "name": _text(leg.get("name"), stay),
        "arrival_hhmm": _clock(_pick(leg, "arrival_hhmm", "arrival_time")),
        "departure_hhmm": _clock(_pick(leg, "departure_hhmm", "departure_time")),
        # The older engine timed a visit under its own name.
        "duration_minutes": _minutes(_pick(leg, "duration_minutes", "visit_duration_minutes")),
        # A negative id is the planner's own number for a place GoYo does not
        # have, so there is nothing to look up.
        "place_id": _whole(leg.get("place_id"), 1, _MAX_ID),
    }
    point = _point(_pick(leg, "lat", "latitude"), _pick(leg, "lon", "longitude"))
    if point:
        found["lat"], found["lon"] = point
    if stay is not None:
        del found["arrival_hhmm"], found["departure_hhmm"]
        # Exact lengths tell the same: the planner fills a day to its last
        # hour, and what it cannot fill it calls free time.
        minutes = found["duration_minutes"]
        if kind == "free":
            del found["duration_minutes"]
        elif kind != "travel" and minutes:
            found["duration_minutes"] = max(1, round(minutes / _ROUND_MINUTES)) * _ROUND_MINUTES
        # Its id or its place on the map would tell anybody the name that was
        # left out, and a name that is missing altogether cannot be judged.
        if found["name"] is None or stay.is_named_by(found["place_id"]):
            found["name"] = found["place_id"] = found["lat"] = found["lon"] = None
    if kind == "travel":
        found["distance_km"] = _number(leg.get("distance_km"), 0, 50_000)
        found["mode"] = _mode(leg.get("mode"))
    if kind == "meal":
        found["meal"] = _word(leg.get("meal"), _MEALS)
    return {key: value for key, value in found.items() if value is not None}


def _around(legs, stay: _Stay) -> tuple[set, set, set]:
    """Which legs of a day are at the stay, which are the way to it, and which
    lie between it and the nearest journey, that journey included.

    Going by neighbours is not enough: the older engine's journeys say nothing
    about where they lead, and dinner can sit between the way back and the
    stay. So the walk goes on from the stay until it has passed a journey."""
    at, way_there, near = set(), set(), set()
    for i, (kind, leg) in enumerate(legs):
        if kind == "travel" and stay.is_at(leg):
            way_there.add(i)
        elif kind == "stay" or stay.is_at(leg):
            at.add(i)
    for i in at | way_there:
        for step in (1, -1) if i in at else (1,):
            j = i + step
            while 0 <= j < len(legs):
                near.add(j)
                if legs[j][0] == "travel":
                    if step == -1:
                        way_there.add(j)
                    break
                j += step
    # A day that opens or closes with a journey does not say from or to where.
    if legs and legs[0][0] == "travel":
        near.add(0)
    if legs and legs[-1][0] == "travel":
        way_there.add(len(legs) - 1)
    return at, way_there, near


# --------------------------------------------------------------------------
# the hidden stay
# --------------------------------------------------------------------------

# About 30 metres, in degrees of latitude: the same building, however the two
# positions were rounded.
_SAME_PLACE = 0.0003

# Every text is compared with every stay, so without an end to both a phone
# could keep the server busy. A trip of 30 days has 60, some with two names.
_MOST_STAYS = 200
# One character can stand for as many as 18 once taken apart; a Korean one is 3.
_FOLD_MAX = _READ_MAX * 3

# Written by the app and the planners when nobody named a stay. Hiding them
# would only blank out "Base" and "End" wherever else they occur.
_UNNAMED = frozenset({"", "base", "base location", "start", "end", "ending point",
                      "hotel"})

# The planner's own label for a start nobody named: "Edinburgh (start)".
_LABEL = re.compile(r"\s*\((day [0-9]+ )?(start|end)\)$")


def _fold(text: str) -> str:
    """For comparing: letters and digits only, no accents or capitals, and
    nothing invisible, which could split a name in two. An apostrophe joins,
    since people leave it out. Letters of one alphabet that look like those
    of another are not caught."""
    text = re.sub("['\u2019\u02bc`]", "", text)
    plain = as_read(unicodedata.normalize("NFKD", text)[:_FOLD_MAX]).casefold()
    return " ".join("".join(ch if ch.isalnum() else " " for ch in plain).split())


def _has_word(text: str, words: str) -> bool:
    return f" {words} " in f" {text} "


def _bare(name: str) -> str:
    """A name as people say it: "balmoral" for "the balmoral hotel". Without
    "hotel" only a long one, or every "Royal Mile" would go with a Royal
    Hotel."""
    name = name.removeprefix("the ") or name
    short = name.removeprefix("hotel ").removesuffix(" hotel")
    return short if len(short) >= 8 else name


class _Stay:
    """Everything known about where they are staying, to keep it out of the
    copy. A trip can have several: each day may start and end somewhere else.
    Its end point counts as one too, because the plan stores it as a stay."""

    def __init__(self, days, payload: dict, known=None):
        self._known = known or {}
        self.names: set[str] = set()
        self.points: set[tuple] = set()
        self.ids: set[int] = set()
        region = _area(payload.get("area"))
        self._region = _fold(region["name"]) if region and _is_region(region) else ""

        for _, legs in days:
            for kind, leg in legs:
                if kind == "stay":
                    self._add(leg)
        for key in ("start_location", "end_location", "stay_location"):
            self._add(payload.get(key))
        for key in ("day_locations", "day_plans"):
            entries = payload.get(key)
            if not isinstance(entries, list):
                continue
            if len(entries) > MAX_DAYS:
                raise TripError(f"A shared trip can have up to {MAX_DAYS} days.")
            for entry in entries:
                if isinstance(entry, dict):
                    self._add(entry.get("start"))
                    self._add(entry.get("end"))
        if max(len(self.names), len(self.points)) > _MOST_STAYS:
            raise TripError("This trip has too many places to stay to share.")
        # Each latitude and longitude in thousandths, about 100 metres, and
        # the two beside it.
        self._figures = {int(abs(value) * 1000) + beside for point in self.points
                         for value in point for beside in (-1, 0, 1)}

    def _add(self, where) -> None:
        if isinstance(where, str):
            where = {"name": where}
        if not isinstance(where, dict):
            return
        self.points |= _points(where)
        place_id = _whole(where.get("place_id"), 1, _MAX_ID)
        if place_id:
            self.ids.add(place_id)
        if isinstance(where.get("name"), str):
            self._add_name(_clean(where["name"][:_READ_MAX]))

    def _add_name(self, name: str) -> None:
        """The whole of it, its first part ("The Balmoral") and any part with
        a number in it ("1 Princes Street", a postcode). Not the rest: hiding
        "Edinburgh" would blank out half the trip."""
        parts = [_fold(part) for part in re.split(r",|/|\s[-\u2013\u2014]\s", _LABEL.sub("", name))]
        found = {" ".join(" ".join(parts).split())}
        for i, (part, after) in enumerate(zip(parts, parts[1:] + [""])):
            if any(map(str.isalpha, part)):
                if i == 0 or any(map(str.isdigit, part)):
                    found.add(part)
            elif part and any(map(str.isalpha, after)):     # "12, Rose Street"
                found.add(f"{part} {after}")
        found |= {_bare(n) for n in found}
        # A name that is part of the region's own gives away only the region.
        # It is what a trip with no stay is given, and without this every
        # "London Eye" of a London trip would lose its name.
        self.names |= {n for n in found - _UNNAMED if not _has_word(self._region, n)}

    def in_text(self, text: str) -> bool:
        if len(unicodedata.normalize("NFKD", text)) > _FOLD_MAX:
            return True         # too long to look through, so not to be shown
        folded = _fold(text)
        for name in self.names:
            # A short name can be part of an ordinary word, Ritz in Moritz,
            # and a house number of a longer one.
            whole = name[0].isdigit() or (len(name) < 8 and name.isascii())
            if _has_word(folded, name) if whole else name in folded:
                return True
        # Or its position, written out.
        return any(int(float(number) * 1000) in self._figures
                   for number in re.findall(r"[0-9]{1,3}\.[0-9]{3,}", text))

    def is_named_by(self, place_id: Optional[int]) -> bool:
        name = self._known.get(place_id, (None,))[0]
        return isinstance(name, str) and self.in_text(_clean(name))

    def is_near(self, point: tuple) -> bool:
        lat, lon = point
        for a, b in self.points:
            if abs(lat - a) < _SAME_PLACE:
                apart = abs(lon - b)
                if (min(apart, 360 - apart) * math.cos(math.radians(lat))
                        < _SAME_PLACE):
                    return True
        return False

    def is_at(self, leg: dict) -> bool:
        """Whether this leg is the stay itself, whatever it calls itself, or
        a journey that leads there."""
        points = _points(leg)
        if any(map(self.is_near, points)):
            return True
        place_id = _whole(leg.get("place_id"), 1, _MAX_ID)
        if place_id in self.ids:
            return True
        now = place_id in self._known and _point(*self._known[place_id][1:])
        if now and self.is_near(now):
            return True
        name = leg.get("name")
        if not isinstance(name, str):
            return False
        name = _fold(_LABEL.sub("", _clean(name[:_READ_MAX])))
        if _kind(leg) != "travel":
            return name in self.names
        # "Travel to The Balmoral". Only when it has no position to go by: it
        # may lead to the Water of Leith, and the stay be in Leith.
        return not points and any(f" {name}".endswith(f" {n}") for n in self.names)


def _points(where: dict) -> set[tuple]:
    """Every position an object can be read as having, under either name."""
    return {point for lat in ("lat", "latitude") for lon in ("lon", "longitude")
            if (point := _point(where.get(lat), where.get(lon)))}


# --------------------------------------------------------------------------
# the request it can be planned again from
# --------------------------------------------------------------------------

# Across, corner to corner. A town is larger; a building or a street is not.
_REGION_KM = 2.0


def _area(raw) -> Optional[dict]:
    """An area the planner would accept, or None. Without one of its map
    fields nothing can be planned, so half an area is none."""
    if not isinstance(raw, dict):
        return None
    name = _text(raw.get("name"), None)
    osm_type = _word(raw.get("osm_type"), ("relation", "way", "node"))
    osm_id = _whole(raw.get("osm_id"), 1, _MAX_OSM_ID)
    box = raw.get("bbox")
    if not (name and osm_type and osm_id and isinstance(box, list) and len(box) == 4):
        return None
    south, north, west, east = box
    if not (_point(south, west) and _point(north, east) and south <= north):
        return None
    area = {"name": name, "osm_type": osm_type, "osm_id": osm_id,
            "bbox": [south, north, west, east]}
    centre = _point(raw.get("lat"), raw.get("lon"))
    if centre:
        area["lat"], area["lon"] = centre
    return area


def _is_region(area: dict) -> bool:
    """Whether an area is too large to be an address. The area search takes
    any text, so somebody can search for their hotel and get the building
    itself: its name, its outline and its centre are then where they stay.
    Anything that is not plainly a region is treated as if it were that, and
    a node never is one: it has no outline, only a box made up around it."""
    south, north, west, east = area["bbox"]
    tall = (north - south) * 111.2
    wide = ((east - west) % 360) * 111.2 * math.cos(math.radians((north + south) / 2))
    return area["osm_type"] != "node" and math.hypot(tall, wide) >= _REGION_KM


def _request(payload: dict, stay: Optional[_Stay]) -> Optional[dict]:
    """The part of the request a recipient may plan again from, or None. The
    planner cannot do without an area and both dates."""
    area = _area(payload.get("area"))
    start, end = _date(payload.get("start_date")), _date(payload.get("end_date"))
    if area is None or start is None or end is None:
        return None
    days = (date.fromisoformat(end) - date.fromisoformat(start)).days + 1
    if not 1 <= days <= MAX_DAYS:
        return None
    if stay is not None:
        if not _is_region(area):
            return None
        # With no stay chosen, the trip starts from this very point.
        if "lat" in area and stay.is_near((area["lat"], area["lon"])):
            del area["lat"], area["lon"]

    request = {"area": area, "start_date": start, "end_date": end}
    windows = _windows(payload.get("day_windows"), days)
    if windows and stay is None:        # see _leg about the hours
        request["day_windows"] = windows
    pace = _word(payload.get("pace"), PACES)
    if pace:
        request["pace"] = pace
    mode = _mode(payload.get("travel_mode"))
    if mode:
        request["travel_mode"] = mode
    if isinstance(payload.get("include_meals"), bool):
        request["include_meals"] = payload["include_meals"]
    return request


def _windows(raw, days: int) -> Optional[list]:
    """Each day's hours, or None if any is wrong: they are matched to the days
    by their order, so one cannot be left out without moving the rest."""
    if not isinstance(raw, list):
        return None
    windows = []
    for entry in raw[:days]:
        if not isinstance(entry, list) or len(entry) != 2:
            return None
        start, end = map(_clock, entry)
        if start is None or end is None or end <= start:
            return None
        windows.append([start, end])
    return windows
