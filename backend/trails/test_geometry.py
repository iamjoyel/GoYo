"""Measuring a route: length, simplification, resampling and climb.

Distance and climb are what the card shows a traveller, so they are pinned
against known figures rather than against the implementation.
"""

import math

import pytest

from trails.geometry import (
    elevation_gain_m,
    haversine_m,
    path_length_m,
    resample,
    simplify,
)


def test_one_degree_of_meridian_is_about_111_km():
    length = path_length_m([(0.0, 10.0), (0.5, 10.0), (1.0, 10.0)])
    assert length == pytest.approx(111_195, rel=0.005)


def test_haversine_ignores_a_third_elevation_value():
    assert haversine_m((55.95, -3.19, 120.0), (55.96, -3.19)) == pytest.approx(
        haversine_m((55.95, -3.19), (55.96, -3.19)))


def test_a_path_of_one_point_has_no_length():
    assert path_length_m([(55.95, -3.19)]) == 0.0


def test_simplify_keeps_the_endpoints_and_drops_collinear_points():
    line = [(55.95 + i * 0.0001, -3.19) for i in range(50)]
    out = simplify(line)
    assert out == [line[0], line[-1]]


def test_simplify_keeps_a_real_corner():
    corner = [(55.95, -3.19), (55.951, -3.19), (55.952, -3.19),
              (55.952, -3.188), (55.952, -3.186)]
    out = simplify(corner)
    assert out[0] == corner[0] and out[-1] == corner[-1]
    assert (55.952, -3.19) in out


def test_simplify_fits_max_points_even_when_every_point_matters():
    # A zigzag of 20 m teeth: at 3 m tolerance every vertex is kept, so only
    # raising the tolerance can bring it under the cap.
    zigzag = [(55.95 + i * 0.0002, -3.19 + (0.0003 if i % 2 else 0.0))
              for i in range(2500)]
    out = simplify(zigzag, max_points=2000)
    assert len(out) <= 2000
    assert out[0] == zigzag[0] and out[-1] == zigzag[-1]


def test_simplify_keeps_the_elevation_on_kept_points():
    pts = [(55.95, -3.19, 10.0), (55.951, -3.19, 20.0), (55.951, -3.188, 30.0)]
    assert simplify(pts) == pts


def test_resample_spaces_points_no_further_apart_than_asked():
    line = [(55.95, -3.19), (55.95 + 0.009, -3.19)]  # about 1 km
    out = resample(line, every_m=25.0)
    assert out[0] == pytest.approx(line[0])
    assert out[-1] == pytest.approx(line[-1])
    gaps = [haversine_m(a, b) for a, b in zip(out, out[1:])]
    assert max(gaps) <= 25.0 + 1e-6
    assert len(out) == 42  # ceil(1000.8 / 25) segments, plus one


def test_resample_caps_the_sample_count():
    line = [(55.95, -3.19), (56.05, -3.19)]  # about 11 km
    out = resample(line, every_m=25.0, max_samples=300)
    assert len(out) == 300
    assert out[-1] == pytest.approx(line[-1])


def test_gain_ignores_noise_inside_the_hysteresis():
    assert elevation_gain_m([10, 11, 10, 11, 10]) == 0


def test_gain_counts_each_climb_from_its_low():
    assert elevation_gain_m([0, 50, 20, 80]) == 110


def test_gain_is_unknown_when_any_height_is_missing():
    assert elevation_gain_m([0, None, 20]) is None


def test_gain_is_unknown_when_any_height_is_not_finite():
    assert elevation_gain_m([0, math.nan, 20]) is None
    assert elevation_gain_m([0, math.inf, 20]) is None


def test_gain_of_no_heights_is_unknown_not_zero():
    assert elevation_gain_m([]) is None
