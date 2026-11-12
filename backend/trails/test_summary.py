"""The one summary every path source goes through: OSM, GPX, paste, draw."""

import pytest

from trails.geometry import path_length_m
from trails.summary import summarise


class FakeDem:
    def __init__(self, heights=None, fail=False):
        self.calls = 0
        self.heights = heights
        self.fail = fail

    def __call__(self, url, *, params=None, data=None, timeout=None):
        self.calls += 1
        if self.fail:
            raise ConnectionError("open-meteo unreachable")
        n = len(params["latitude"].split(","))
        return {"elevation": self.heights(n) if self.heights else [100.0] * n}


def _line(n, step=0.0001, ele=None):
    return [(55.95 + i * step, -3.19) if ele is None
            else (55.95 + i * step, -3.19, ele(i)) for i in range(n)]


def test_gpx_heights_are_used_and_nothing_is_fetched():
    dem = FakeDem()
    pts = _line(41, ele=lambda i: 10.0 + i * 5)  # 200 m of climb over ~445 m
    out = summarise(pts, "normal", dem)
    assert dem.calls == 0
    assert out["elevation_source"] == "gpx"
    assert out["elevation_gain_m"] == 200
    # 0.445 km at 4.5 km/h is 5.9 min, plus 20 min of climb.
    assert out["duration_min"] == 26
    assert out["terrain"] == "normal"


def test_dem_heights_when_the_gpx_has_none():
    dem = FakeDem(heights=lambda n: [float(i) * 10 for i in range(n)])
    out = summarise(_line(41), "rough", dem)
    assert dem.calls == 1
    assert out["elevation_source"] == "dem"
    assert out["elevation_gain_m"] > 0
    assert out["duration_min"] is not None
    # Stored points carry no height: the DEM samples are not the path's points.
    assert all(p[2] is None for p in out["path"])


def test_dem_failure_leaves_climb_and_time_unknown_but_keeps_the_distance():
    out = summarise(_line(41), "normal", FakeDem(fail=True))
    assert out["elevation_gain_m"] is None
    assert out["duration_min"] is None
    assert out["elevation_source"] is None
    assert out["distance_m"] == pytest.approx(445, abs=2)
    assert isinstance(out["distance_m"], int)


def test_a_long_route_is_stored_in_at_most_2000_points():
    zigzag = [(55.95 + i * 0.00005, -3.19 + (0.0003 if i % 2 else 0.0))
              for i in range(2500)]
    out = summarise(zigzag, "normal", FakeDem())
    assert len(out["path"]) <= 2000
    # Distance is measured on what was walked, not on the simplified line.
    assert out["distance_m"] == round(path_length_m(zigzag))
    assert out["distance_m"] > path_length_m([p[:2] for p in out["path"]])


def test_path_is_lat_lon_ele_lists():
    pts = [(55.95, -3.19, 12.34), (55.951, -3.19, 15.0), (55.951, -3.188, 9.0)]
    out = summarise(pts, "normal", FakeDem())
    assert out["path"] == [[55.95, -3.19, 12.3], [55.951, -3.19, 15.0],
                           [55.951, -3.188, 9.0]]


def test_an_unknown_terrain_is_stored_as_normal():
    assert summarise(_line(3), "lava", FakeDem())["terrain"] == "normal"


@pytest.mark.parametrize("points", [[], [(55.95, -3.19)]])
def test_a_route_needs_two_points(points):
    with pytest.raises(ValueError, match="A route needs at least 2 points"):
        summarise(points, "normal", FakeDem())
