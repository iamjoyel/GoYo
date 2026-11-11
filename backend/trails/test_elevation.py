"""Heights from the Open-Meteo Elevation API, 100 points a call.

Any failure is None for the whole profile: a climb measured over two thirds
of a route is not the route's climb.
"""

import pytest

from trails.elevation import (
    OPEN_METEO_ELEVATION_URL,
    lookup_elevations,
    profile_for,
)


class FakeElevation:
    """Answers each batch with its latitudes as heights, and records calls."""

    def __init__(self, fail_on_call=None, answer=None):
        self.calls = []
        self.fail_on_call = fail_on_call
        self.answer = answer

    def __call__(self, url, *, params=None, data=None, timeout=None):
        self.calls.append((url, params, data, timeout))
        if self.fail_on_call == len(self.calls):
            return None
        if self.answer is not None:
            return self.answer(params)
        lats = params["latitude"].split(",")
        return {"elevation": [float(x) for x in lats]}


def _points(n):
    return [(55.0 + i * 0.00001, -3.0) for i in range(n)]


def test_250_points_go_in_three_batches_and_come_back_in_order():
    fake = FakeElevation()
    pts = _points(250)
    out = lookup_elevations(pts, fake)
    assert [len(c[1]["latitude"].split(",")) for c in fake.calls] == [100, 100, 50]
    assert all(c[0] == OPEN_METEO_ELEVATION_URL for c in fake.calls)
    assert all(c[3] is not None for c in fake.calls)  # never an unbounded wait
    assert out == pytest.approx([round(p[0], 5) for p in pts])


def test_coordinates_are_sent_comma_joined_at_five_decimals():
    fake = FakeElevation()
    lookup_elevations([(55.123456789, -3.987654321), (55.5, -3.5)], fake)
    params = fake.calls[0][1]
    assert params["latitude"] == "55.12346,55.50000"
    assert params["longitude"] == "-3.98765,-3.50000"


def test_one_batch_failing_fails_the_whole_lookup():
    assert lookup_elevations(_points(250), FakeElevation(fail_on_call=2)) is None


def test_an_exception_inside_http_get_is_a_failure_not_a_crash():
    def boom(url, *, params=None, data=None, timeout=None):
        raise TimeoutError("open-meteo is slow today")
    assert lookup_elevations(_points(3), boom) is None


@pytest.mark.parametrize("body", [
    ["not", "a", "dict"],
    {"reason": "rate limited"},
    {"elevation": "high"},
    {"elevation": [1.0]},              # fewer heights than points
    {"elevation": [1.0, None, 3.0]},
    {"elevation": [1.0, "2", 3.0]},
    {"elevation": [1.0, True, 3.0]},
])
def test_a_malformed_answer_is_a_failure(body):
    fake = FakeElevation(answer=lambda params: body)
    assert lookup_elevations(_points(3), fake) is None


def test_no_points_is_nothing_measured():
    fake = FakeElevation()
    assert lookup_elevations([], fake) is None
    assert fake.calls == []


def test_points_with_their_own_heights_need_no_lookup():
    fake = FakeElevation()
    pts = [(55.0, -3.0, 10.0), (55.001, -3.0, 25.5), (55.002, -3.0, 20.0)]
    assert profile_for(pts, fake) == [10.0, 25.5, 20.0]
    assert fake.calls == []


def test_one_point_without_a_height_sends_the_route_to_the_dem():
    fake = FakeElevation()
    pts = [(55.0, -3.0, 10.0), (55.001, -3.0), (55.002, -3.0, float("nan"))]
    out = profile_for(pts, fake)
    assert len(fake.calls) == 1
    # Resampled every ~25 m along a ~222 m path: both ends plus the middle.
    assert len(out) == 10


def test_a_long_route_is_capped_at_three_calls():
    fake = FakeElevation()
    pts = [(55.0, -3.0), (55.2, -3.0)]  # about 22 km
    out = profile_for(pts, fake)
    assert len(fake.calls) == 3
    assert len(out) == 300
