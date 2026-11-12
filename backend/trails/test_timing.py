"""Walking time: 4.5 km/h, Naismith's 10 min per 100 m of climb, and a
terrain factor. An unknown climb gives an unknown time, never the flat one."""

import math

from trails.timing import hike_minutes, normalise_terrain


def test_flat_hour_at_walking_pace():
    assert hike_minutes(4500, 0, "normal") == 60


def test_climb_adds_ten_minutes_per_hundred_metres():
    assert hike_minutes(4500, 600, "normal") == 120


def test_rough_terrain_slows_the_whole_walk():
    assert hike_minutes(4500, 600, "rough") == 144


def test_very_rough_terrain():
    assert hike_minutes(4500, 600, "very_rough") == 180


def test_unknown_climb_means_unknown_time():
    assert hike_minutes(4500, None, "normal") is None


def test_non_finite_inputs_mean_unknown_time():
    assert hike_minutes(4500, math.nan, "normal") is None
    assert hike_minutes(math.nan, 0, "normal") is None
    assert hike_minutes(math.inf, 0, "normal") is None
    assert hike_minutes(None, 0, "normal") is None


def test_rounds_up_and_is_at_least_a_minute():
    assert hike_minutes(80, 0, "normal") == 2  # 1.07 min
    assert hike_minutes(0, 0, "normal") == 1


def test_unknown_terrain_falls_back_to_normal():
    assert normalise_terrain("lava") == "normal"
    assert normalise_terrain(None) == "normal"
    assert normalise_terrain(3) == "normal"
    assert hike_minutes(4500, 0, "lava") == 60


def test_terrain_spelling_is_forgiving():
    assert normalise_terrain(" Rough ") == "rough"
    assert normalise_terrain("very rough") == "very_rough"
    assert normalise_terrain("very-rough") == "very_rough"


def test_negative_inputs_are_not_measurements():
    assert hike_minutes(-10, 0, "normal") is None
    assert hike_minutes(4500, -5, "normal") is None
