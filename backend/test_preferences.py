"""Spec for preferences.py -- what the system learns about a traveller.

The signal is what someone SAVED. Every saved itinerary says something about
the kind of trip they want; the job here is to turn a run of those into a
score per preference rather than a yes/no flag, and to do it gradually, so one
save nudges the profile instead of redefining the person.

The rule that must never bend: **not saving is neutral, never negative.** A
traveller may have looked at a plan and meant to come back to it. Treating an
unsaved plan as a rejection would teach the system the opposite of the truth.

Pure module: dicts and floats in, a profile out. No FastAPI, no SQLAlchemy --
the same rule itinerary/ follows, so every property below is testable without
a database.
"""

import pytest

from preferences import (
    PreferenceProfile,
    SAVED_ITINERARY_WEIGHT,
    UNSAVED_ITINERARY_WEIGHT,
    blend,
    confidence,
    observe,
    profile_from_events,
)


def _obs(**dims):
    return dims


# --------------------------------------------------------------------------
# gradual, not decisive
# --------------------------------------------------------------------------

def test_one_save_moves_the_profile_without_taking_it_over():
    """A single trip is evidence, not a verdict."""
    profile = PreferenceProfile()
    after = observe(profile, _obs(museum=1.0), weight=SAVED_ITINERARY_WEIGHT)

    assert after.scores["museum"] > profile.scores.get("museum", 0.5)
    # ...but nowhere near "this person only likes museums"
    assert after.scores["museum"] < 0.8


def test_repeated_saves_converge_towards_the_thing_being_saved():
    profile = PreferenceProfile()
    for _ in range(20):
        profile = observe(profile, _obs(museum=1.0), weight=SAVED_ITINERARY_WEIGHT)

    assert profile.scores["museum"] > 0.9


def test_a_taste_can_change_back():
    """Someone who saved museums for a year and then saves nothing but
    beaches must be able to become a beach person again."""
    profile = PreferenceProfile()
    for _ in range(20):
        profile = observe(profile, _obs(museum=1.0), weight=SAVED_ITINERARY_WEIGHT)
    high_water = profile.scores["museum"]

    for _ in range(20):
        profile = observe(profile, _obs(beach=1.0), weight=SAVED_ITINERARY_WEIGHT)

    assert profile.scores["beach"] > 0.9
    assert profile.scores["museum"] < high_water


# --------------------------------------------------------------------------
# the rule: unsaved is neutral
# --------------------------------------------------------------------------

def test_an_unsaved_plan_changes_nothing_at_all():
    """Not saving is not rejecting. The traveller may simply not have got
    round to it."""
    profile = observe(PreferenceProfile(), _obs(museum=1.0),
                      weight=SAVED_ITINERARY_WEIGHT)
    before = dict(profile.scores)

    after = observe(profile, _obs(castle=1.0), weight=UNSAVED_ITINERARY_WEIGHT)

    assert after.scores == before


def test_the_unsaved_weight_is_zero_and_never_negative():
    assert UNSAVED_ITINERARY_WEIGHT == 0
    assert SAVED_ITINERARY_WEIGHT > 0


def test_absence_retires_a_preference_slowly_and_never_inverts_it():
    """A saved trip with no museum in it says something about what WAS in it.

    It may retire an old preference -- otherwise every dimension ever saved
    ratchets toward 1.0 and a taste can never change -- but it drifts back
    toward NEUTRAL, never below. "I no longer have evidence you like museums"
    is truthful; "you dislike museums" is not, and absence must never produce
    it however long it goes on.
    """
    profile = observe(PreferenceProfile(), _obs(museum=1.0),
                      weight=SAVED_ITINERARY_WEIGHT)
    museum_before = profile.scores["museum"]

    after = observe(profile, _obs(beach=1.0), weight=SAVED_ITINERARY_WEIGHT)

    # barely moves on one trip -- far less than actually saving a museum would
    drift = museum_before - after.scores["museum"]
    assert 0 < drift < (museum_before - 0.5) * 0.1
    assert after.scores["museum"] > 0.5

    # ...and a hundred museum-free trips still cannot make it a dislike
    for _ in range(100):
        after = observe(after, _obs(beach=1.0), weight=SAVED_ITINERARY_WEIGHT)
    assert after.scores["museum"] >= 0.5


# --------------------------------------------------------------------------
# confidence
# --------------------------------------------------------------------------

def test_a_brand_new_profile_is_not_trusted():
    assert confidence(PreferenceProfile()) == 0.0


def test_confidence_grows_with_evidence_and_never_exceeds_one():
    profile = PreferenceProfile()
    seen = [confidence(profile)]
    for _ in range(30):
        profile = observe(profile, _obs(museum=1.0), weight=SAVED_ITINERARY_WEIGHT)
        seen.append(confidence(profile))

    assert seen == sorted(seen), "confidence must never fall as evidence arrives"
    assert seen[-1] <= 1.0
    assert seen[-1] > seen[0]


# --------------------------------------------------------------------------
# blending with what the traveller told us outright
# --------------------------------------------------------------------------

def test_a_new_traveller_is_planned_from_what_they_stated():
    """Cold start: the travel preferences set on the profile screen are all
    we have, and they should count fully until behaviour says otherwise."""
    stated = {"museum", "castle"}
    blended = blend(PreferenceProfile(), stated=stated)

    assert blended["museum"] > 0.7
    assert blended["castle"] > 0.7


def test_behaviour_takes_over_from_stated_preferences_as_it_accumulates():
    learned = PreferenceProfile()
    for _ in range(40):
        learned = observe(learned, _obs(beach=1.0), weight=SAVED_ITINERARY_WEIGHT)

    blended = blend(learned, stated={"museum"})

    # What they said still counts -- it is never simply discarded...
    assert blended["museum"] > 0.5
    # ...but forty saved beach trips is the stronger statement.
    assert blended["beach"] > blended["museum"]


def test_stating_nothing_and_doing_nothing_is_a_flat_profile_not_an_error():
    assert blend(PreferenceProfile(), stated=set()) == {}


# --------------------------------------------------------------------------
# folding a whole history
# --------------------------------------------------------------------------

def test_a_history_folds_into_the_same_answer_as_observing_one_by_one():
    events = [
        {"weight": SAVED_ITINERARY_WEIGHT, "dimensions": {"museum": 1.0}},
        {"weight": SAVED_ITINERARY_WEIGHT, "dimensions": {"castle": 1.0}},
    ]
    folded = profile_from_events(events)

    stepwise = PreferenceProfile()
    for event in events:
        stepwise = observe(stepwise, event["dimensions"], weight=event["weight"])

    assert folded.scores == pytest.approx(stepwise.scores)


def test_a_malformed_event_is_skipped_rather_than_corrupting_the_profile():
    events = [
        {"weight": SAVED_ITINERARY_WEIGHT, "dimensions": {"museum": 1.0}},
        {"weight": SAVED_ITINERARY_WEIGHT, "dimensions": "not a dict"},
        {"nonsense": True},
        {"weight": SAVED_ITINERARY_WEIGHT, "dimensions": {"castle": "high"}},
    ]

    profile = profile_from_events(events)

    assert "museum" in profile.scores
    assert "castle" not in profile.scores


def test_every_score_stays_inside_zero_and_one_whatever_arrives():
    profile = PreferenceProfile()
    for value in (5.0, -3.0, 1.0, 0.0):
        profile = observe(profile, _obs(museum=value), weight=SAVED_ITINERARY_WEIGHT)
        assert 0.0 <= profile.scores["museum"] <= 1.0


# --------------------------------------------------------------------------
# what a trip says about the person who saved it
# --------------------------------------------------------------------------

def test_every_category_in_a_saved_trip_is_a_vote_for_it():
    from preferences import dimensions_from_itinerary

    dims = dimensions_from_itinerary(
        category_names=["Museum", "Castle"], rating_counts=[100],
        total_distance_km=10, num_days=1, includes_meals=False)

    assert dims["Museum"] == 1.0
    assert dims["Castle"] == 1.0


def test_a_trip_of_quiet_places_reads_as_a_taste_for_hidden_gems():
    from preferences import dimensions_from_itinerary

    quiet = dimensions_from_itinerary(
        category_names=[], rating_counts=[3, 5, 8],
        total_distance_km=10, num_days=1, includes_meals=False)
    famous = dimensions_from_itinerary(
        category_names=[], rating_counts=[900, 1200],
        total_distance_km=10, num_days=1, includes_meals=False)

    assert quiet["hidden_gems"] > famous["hidden_gems"]
    assert famous["popular_spots"] > quiet["popular_spots"]


def test_a_tight_trip_reads_as_a_preference_for_short_drives():
    from preferences import dimensions_from_itinerary

    tight = dimensions_from_itinerary(
        category_names=[], rating_counts=[], total_distance_km=8,
        num_days=1, includes_meals=False)
    sprawling = dimensions_from_itinerary(
        category_names=[], rating_counts=[], total_distance_km=180,
        num_days=1, includes_meals=False)

    assert tight["short_drives"] > sprawling["short_drives"]


def test_a_trip_without_meals_says_nothing_about_meals():
    """Silence, not a vote against -- observe() reads an absent dimension as
    no evidence either way."""
    from preferences import dimensions_from_itinerary

    dims = dimensions_from_itinerary(
        category_names=["Museum"], rating_counts=[10],
        total_distance_km=5, num_days=1, includes_meals=False)

    assert "meals" not in dims


def test_an_empty_trip_produces_no_observations_rather_than_zeros():
    from preferences import dimensions_from_itinerary

    dims = dimensions_from_itinerary(
        category_names=[], rating_counts=[], total_distance_km=0,
        num_days=0, includes_meals=False)

    assert dims == {}
