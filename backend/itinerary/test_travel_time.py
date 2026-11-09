"""Travel minutes per mode, from what the router can actually tell us.

The public OSRM server GoYo uses serves ONE profile, car. Asked for walking,
cycling or "foot" it answers with the car route and the car's minutes (the
same Edinburgh pair: 2041 m, 5.4 min, for every profile). So the only honest
inputs are a routed driving time and a road distance, and every other mode
has to be worked out from the distance -- never by relabelling the car.
"""

import math

import pytest

from itinerary import travel_time
from itinerary.travel_time import TRANSIT_NOTICE, minutes_for


def test_driving_uses_the_routed_time_when_there_is_one():
    assert minutes_for("driving", 9.0, routed_driving_minutes=12) == 12


def test_driving_without_a_route_is_estimated_from_distance():
    assert minutes_for("driving", 45.0) == 60


def test_walking_never_takes_the_cars_minutes():
    # 4.5 km at walking pace is an hour, whatever the car would take.
    assert minutes_for("walking", 4.5, routed_driving_minutes=6) == 60


def test_cycling_never_takes_the_cars_minutes():
    assert minutes_for("cycling", 15.0, routed_driving_minutes=20) == 60


def test_transit_is_not_driving_relabelled():
    driving = minutes_for("driving", 9.0, routed_driving_minutes=12)
    transit = minutes_for("transit", 9.0, routed_driving_minutes=12)
    # Getting to a stop and waiting, then the ride: 10 + 30 minutes.
    assert transit == 40
    assert transit != driving


def test_a_short_transit_hop_is_a_walk():
    # Nobody waits ten minutes for a bus to go 500 m.
    assert minutes_for("transit", 0.5) == minutes_for("walking", 0.5)


def test_transit_is_never_slower_than_walking_the_same_hop():
    for km in (0.2, 0.8, 1.0, 1.5, 3.0, 12.0):
        assert minutes_for("transit", km) <= minutes_for("walking", km)


def test_a_real_hop_is_at_least_a_minute():
    for mode in ("driving", "transit", "walking", "cycling"):
        assert minutes_for(mode, 0.01) >= 1


@pytest.mark.parametrize("mode", ["bus", "teleport", "", None])
def test_an_unknown_mode_is_an_error_not_a_guess(mode):
    # requirements.py has already turned "bus" into "transit" by the time a
    # mode gets here; anything else reaching this far is a bug to surface.
    with pytest.raises(ValueError):
        minutes_for(mode, 3.0)


@pytest.mark.parametrize("km", [math.nan, math.inf, -1.0])
def test_a_distance_that_is_not_a_distance_is_an_error(km):
    with pytest.raises(ValueError):
        minutes_for("walking", km)


def test_the_transit_notice_says_it_is_an_estimate():
    lowered = TRANSIT_NOTICE.lower()
    assert "estimate" in lowered
    assert "timetable" in lowered


def test_only_driving_is_routed():
    assert travel_time.ROUTED_MODES == ("driving",)
