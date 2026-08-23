"""Spec for place_signals.py -- the travel attributes GoYo can honestly derive.

The places table is the factual source of truth, so nothing here may invent a
number. Every value is computed from something real that already exists:
saves, completed visits, ratings, and the category's own default visit length.

Which is also why not everything on the wishlist is here. A "tourist level"
computed from how many people saved a place is a real measurement of GoYo
users; a subcategory guessed from a description would be a model's opinion
presented as a fact about the world, and this table is the wrong place for it.
"""

import pytest

from place_signals import (
    derive_hidden_gem_score,
    derive_popularity_score,
    derive_tourist_level,
    derive_visit_minutes,
)


# --------------------------------------------------------------------------
# popularity -- how much attention a place actually gets
# --------------------------------------------------------------------------

def test_a_place_nobody_engages_with_scores_low_and_one_everybody_does_scores_high():
    quiet = derive_popularity_score(saves=0, visits=0, num_ratings=0, area_max=200)
    busy = derive_popularity_score(saves=40, visits=30, num_ratings=800, area_max=200)

    assert quiet < 0.1
    assert busy > 0.8


def test_popularity_is_relative_to_the_area_not_to_the_world():
    """Fifty ratings is a landmark in a small town and a footnote in London.
    Ranking inside one trip only ever compares places in one area."""
    small_town = derive_popularity_score(saves=2, visits=1, num_ratings=50, area_max=60)
    big_city = derive_popularity_score(saves=2, visits=1, num_ratings=50, area_max=5000)

    assert small_town > big_city


def test_an_area_with_no_engagement_at_all_does_not_divide_by_zero():
    assert derive_popularity_score(saves=0, visits=0, num_ratings=0, area_max=0) == 0.0


def test_the_busiest_place_in_an_area_reaches_the_top_of_the_scale():
    """An earlier formula divided by (engagement + area_max), which looked
    like a saturating curve and was not: area_max IS the largest engagement in
    the area, so nothing could exceed 0.5, the scale lived in its bottom half
    and "very_touristy" was unreachable for every place in every area."""
    busiest = derive_popularity_score(saves=0, visits=0, num_ratings=100, area_max=100)

    assert busiest == pytest.approx(1.0)
    assert derive_tourist_level(busiest) == "very_touristy"


def test_the_scale_actually_discriminates_between_quiet_places():
    """The interesting distinction is between "nobody goes" and "a few people
    go", not between the two busiest places in town."""
    barely = derive_popularity_score(saves=0, visits=0, num_ratings=1, area_max=100)
    some = derive_popularity_score(saves=0, visits=0, num_ratings=25, area_max=100)

    assert barely < some
    assert some - barely > 0.2


def test_popularity_never_leaves_the_zero_to_one_range():
    absurd = derive_popularity_score(saves=10_000, visits=10_000,
                                     num_ratings=10_000, area_max=1)
    assert 0.0 <= absurd <= 1.0


# --------------------------------------------------------------------------
# hidden gems -- well liked, not yet busy
# --------------------------------------------------------------------------

def test_a_hidden_gem_is_well_rated_and_quiet():
    gem = derive_hidden_gem_score(rating=4.7, popularity=0.05)
    famous = derive_hidden_gem_score(rating=4.7, popularity=0.95)

    assert gem > famous
    assert gem > 0.7


def test_somewhere_quiet_because_it_is_bad_is_not_a_hidden_gem():
    """The whole idea is "worth finding". Empty and mediocre is just empty."""
    poor_and_quiet = derive_hidden_gem_score(rating=2.1, popularity=0.05)

    assert poor_and_quiet < 0.4


def test_an_unrated_place_is_not_claimed_as_a_gem_on_no_evidence():
    assert derive_hidden_gem_score(rating=None, popularity=0.05) == pytest.approx(0.5, abs=0.2)


# --------------------------------------------------------------------------
# tourist level
# --------------------------------------------------------------------------

def test_tourist_level_names_the_band_rather_than_a_number():
    """A number here would imply a precision the underlying data does not
    have. Three honest bands are more useful than a false decimal."""
    assert derive_tourist_level(0.95) == "very_touristy"
    assert derive_tourist_level(0.5) == "popular"
    assert derive_tourist_level(0.02) == "off_the_beaten_path"


# --------------------------------------------------------------------------
# visit length
# --------------------------------------------------------------------------

def test_the_categorys_own_default_is_used_until_there_is_better_evidence():
    assert derive_visit_minutes(category_default=45, observed=[]) == 45


def test_real_visits_take_over_from_the_default_once_there_are_enough():
    """A handful of visits is noise; a run of them is knowledge."""
    few = derive_visit_minutes(category_default=45, observed=[120, 130])
    many = derive_visit_minutes(category_default=45, observed=[120] * 30)

    assert few < many
    assert many > 100


def test_an_absurd_observation_cannot_drag_the_estimate_anywhere_silly():
    """Somebody who left the app open overnight is not evidence that a
    viewpoint takes fourteen hours."""
    result = derive_visit_minutes(category_default=45, observed=[40, 50, 45, 900])

    assert result < 120


def test_no_category_default_and_no_visits_still_yields_something_usable():
    assert derive_visit_minutes(category_default=None, observed=[]) > 0
