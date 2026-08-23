"""What the system learns about a traveller, from what they save.

The signal is the **save**. Every saved itinerary says something about the
kind of trip someone wants: the categories of places in it, whether they were
famous or quiet, how far it drove, whether it stopped to eat. This module
turns a run of those into a *score* per preference rather than a yes/no flag,
and updates it gradually — one save nudges the profile, it does not redefine
the person.

Two rules that do not bend:

**Not saving is neutral, never negative.** A traveller may have looked at a
plan and meant to come back to it. Recording that as a rejection would teach
the system the opposite of the truth, so an unsaved plan is recorded (it is
worth being able to measure save rate later) at weight zero, and weight zero
changes nothing.

**Absence is not evidence against.** A saved trip with no museum in it says
something about what WAS in it. So an unmentioned dimension is not pushed
down — it only drifts back toward NEUTRAL, and very slowly. "I no longer have
evidence you like museums" is a truthful thing to learn from twenty beach
trips; "you dislike museums" is not, and no amount of absence will produce it.
Without that drift the profile would ratchet: every dimension ever saved
climbs toward 1.0, nothing ever comes down, and a taste could never change.

Pure module: dicts and floats in, a profile out. No FastAPI, no SQLAlchemy —
the same rule `itinerary/` follows, so every property here is testable without
a database, and the storage layer in main.py is free to change underneath it.
"""

from __future__ import annotations

from dataclasses import dataclass, field

# --------------------------------------------------------------------------
# Tuning. Judgement calls, not measurements. The tests assert PROPERTIES --
# "gradual", "converges", "recoverable" — never these exact numbers, so they
# can be retuned without a test rewrite (the convention scoring.py follows).
# --------------------------------------------------------------------------

# How much of the gap between the current score and the observed one a single
# saved trip closes. Small on purpose: the whole point is that the system
# learns from "multiple saved itineraries instead of changing dramatically
# after a single save".
_LEARNING_RATE = 0.12

# Where a preference sits before anything is known about it. Neutral, not
# zero: an untouched dimension should neither help nor hurt a candidate.
_NEUTRAL = 0.5

# Saves needed before the learned profile is trusted on its own. Confidence
# rises smoothly toward 1 across roughly this many; it is the scale, not a
# threshold.
_CONFIDENCE_SATURATION = 12

# How far an unmentioned dimension drifts back toward neutral per observation.
# An order of magnitude below the learning rate, so a single trip without a
# museum in it is not readable as a statement about museums, while a long run
# of them is.
_DECAY_RATE = 0.015

# However much behaviour accumulates, what the traveller actually TOLD us
# keeps this share of the say. Someone who ticked "museums" and has not been
# to one yet may simply not have had the chance, and a system that stopped
# listening to them entirely would be worse than one that never asked.
_MIN_STATED_WEIGHT = 0.15

# A save is the strong positive signal. An unsaved plan is recorded so save
# rate stays measurable, and weighted zero so it teaches nothing.
SAVED_ITINERARY_WEIGHT = 1.0
UNSAVED_ITINERARY_WEIGHT = 0.0

# Saving a spot card is a narrower "yes" than saving a whole trip: it says
# something about one place rather than about a kind of day, so it teaches
# less. Completing a place is stronger than saving one -- they actually went.
SAVED_PLACE_WEIGHT = 0.4
VISITED_PLACE_WEIGHT = 0.6


@dataclass
class PreferenceProfile:
    """One traveller's learned tastes: dimension -> 0..1, plus how much
    evidence is behind them.

    Dimensions are open — a category name ("Museum"), or a trip trait
    ("hidden_gems", "short_drives"). Nothing here enumerates them, which is
    what lets a new signal be added without touching this module.
    """

    scores: dict[str, float] = field(default_factory=dict)
    events_seen: int = 0

    def score(self, dimension: str) -> float:
        """This traveller's taste for `dimension`, or neutral if unseen."""
        return self.scores.get(dimension, _NEUTRAL)


def observe(profile: PreferenceProfile, dimensions: dict[str, float],
            weight: float) -> PreferenceProfile:
    """Fold one observation in, returning a new profile.

    `weight` scales how much this observation is allowed to move things, so
    the same function handles a strong signal (a save) and a neutral one (a
    plan that was merely generated) without branching on event type — which
    is what lets future signals arrive as new weights rather than new code.
    """
    if weight <= 0 or not isinstance(dimensions, dict):
        return profile

    rate = _LEARNING_RATE * weight
    scores = dict(profile.scores)
    moved = False
    mentioned: set[str] = set()
    for dimension, observed in dimensions.items():
        if not isinstance(dimension, str) or not dimension:
            continue
        if isinstance(observed, bool) or not isinstance(observed, (int, float)):
            # A malformed value is skipped rather than coerced: guessing what
            # "high" meant would quietly corrupt a profile that is otherwise
            # only ever moved by real evidence.
            continue
        target = _clamp(float(observed))
        current = scores.get(dimension, _NEUTRAL)
        scores[dimension] = _clamp(current + (target - current) * rate)
        mentioned.add(dimension)
        moved = True

    if not moved:
        return profile

    # Everything this observation did not mention drifts back toward neutral.
    # Toward, never past: absence retires an old preference, it never inverts
    # one into a dislike.
    decay = _DECAY_RATE * weight
    for dimension in scores:
        if dimension in mentioned:
            continue
        scores[dimension] = _clamp(
            scores[dimension] + (_NEUTRAL - scores[dimension]) * decay)
    return PreferenceProfile(scores=scores, events_seen=profile.events_seen + 1)


def confidence(profile: PreferenceProfile) -> float:
    """How far to trust the learned profile over what the traveller stated.

    Zero for someone brand new — with no history there is nothing to trust —
    rising smoothly with each save and never quite reaching certainty.
    """
    if profile.events_seen <= 0:
        return 0.0
    return min(1.0, profile.events_seen / _CONFIDENCE_SATURATION)


def blend(profile: PreferenceProfile, stated: set[str]) -> dict[str, float]:
    """The profile the ranker should actually use: what they DID, weighted
    against what they SAID.

    Cold start is the case that matters. A traveller with no history has only
    the travel preferences they set on their profile screen, and those should
    count fully. As saves accumulate, behaviour takes over — but what they
    said is never simply discarded, because someone who ticked "museums" and
    has not been to one yet may just not have had the chance.
    """
    # What they said always keeps a share of the say, however much behaviour
    # has accumulated -- see _MIN_STATED_WEIGHT.
    stated_weight = max(1.0 - confidence(profile), _MIN_STATED_WEIGHT)
    dimensions = set(profile.scores) | {s for s in stated if isinstance(s, str) and s}

    blended: dict[str, float] = {}
    for dimension in dimensions:
        learned = profile.scores.get(dimension, _NEUTRAL)
        # A stated preference is an explicit "yes"; anything unstated is not a
        # "no", it is silence, so it reads as neutral rather than as zero.
        declared = 1.0 if dimension in stated else _NEUTRAL
        blended[dimension] = _clamp(
            declared * stated_weight + learned * (1.0 - stated_weight))
    return blended


def profile_from_events(events: list[dict]) -> PreferenceProfile:
    """Rebuild a profile from an ordered behaviour history.

    Order matters and is meant to: the EMA in `observe` weights recent saves
    more heavily than old ones, which is how a taste is allowed to change.
    Rebuilding from the raw stream is also what makes the stored profile
    disposable — it can always be recomputed, so it is a cache of the events
    rather than a second source of truth.
    """
    profile = PreferenceProfile()
    for event in events:
        if not isinstance(event, dict):
            continue
        dimensions = event.get("dimensions")
        weight = event.get("weight", 0)
        if not isinstance(dimensions, dict):
            continue
        if isinstance(weight, bool) or not isinstance(weight, (int, float)):
            continue
        profile = observe(profile, dimensions, weight=float(weight))
    return profile


def _clamp(value: float) -> float:
    return max(0.0, min(1.0, value))


# --------------------------------------------------------------------------
# Turning a trip into an observation
# --------------------------------------------------------------------------

# A place with fewer ratings than this is the kind of find people mean by a
# hidden gem; well past it, it is somewhere everybody already goes.
_HIDDEN_GEM_RATING_COUNT = 40

# Kilometres per day beyond which a trip stops being a short-hop day and
# starts being a driving day.
_SHORT_DRIVE_KM_PER_DAY = 30.0


def dimensions_from_itinerary(
    *,
    category_names: list[str],
    rating_counts: list[int],
    total_distance_km: float,
    num_days: int,
    includes_meals: bool,
) -> dict[str, float]:
    """What one trip says about the traveller who saved it.

    Every category in it is a vote for that category. The rest are traits the
    trip has as a whole -- whether it leaned on quiet finds or famous names,
    whether it drove far, whether it stopped to eat.

    Only what the trip actually demonstrates appears here. A trip with no
    meals says nothing about meals rather than voting against them, because
    `observe` reads an absent dimension as silence (see this module's header).
    """
    dimensions: dict[str, float] = {}
    for name in category_names:
        if isinstance(name, str) and name:
            dimensions[name] = 1.0

    if rating_counts:
        counts = [c for c in rating_counts if isinstance(c, int) and c >= 0]
        if counts:
            average = sum(counts) / len(counts)
            # Two sides of one observation, not two independent votes: a trip
            # of quiet places is equally a trip that avoided the famous ones.
            gem = _clamp(1.0 - average / (_HIDDEN_GEM_RATING_COUNT * 2))
            dimensions["hidden_gems"] = gem
            dimensions["popular_spots"] = _clamp(1.0 - gem)

    if num_days > 0 and total_distance_km >= 0:
        per_day = total_distance_km / num_days
        dimensions["short_drives"] = _clamp(1.0 - per_day / (_SHORT_DRIVE_KM_PER_DAY * 2))

    if includes_meals:
        dimensions["meals"] = 1.0

    return dimensions
