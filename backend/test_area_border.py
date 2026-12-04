"""The border check (`point_in_area`) behind Home's top spots, places search, the
trip planner and the areas list.

A country's border has tens of thousands of points, and the check used to walk all
of them for every spot: 6.6-8.8 seconds for one Home request. It now looks only at
the part of the border at the spot's own latitude, and these tests hold it to the
plain test's answers.

Same DB hazard as test_place_hours_api.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import math
import os
import random
import sys

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_area_border.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _plain(lat, lon, geometry):
    """Ray casting over every edge: the answer the fast check must give."""
    polygons = ([geometry["coordinates"]] if geometry["type"] == "Polygon"
                else geometry["coordinates"])
    for rings in polygons:
        odd = False
        for ring in rings:
            j = len(ring) - 1
            for i in range(len(ring)):
                xi, yi, xj, yj = ring[i][0], ring[i][1], ring[j][0], ring[j][1]
                if (yi > lat) != (yj > lat) and lon < (xj - xi) * (lat - yi) / (yj - yi) + xi:
                    odd = not odd
                j = i
        if odd:
            return True
    return False


def _coast(rng, lat, lon, size, points):
    """A closed, jagged ring around (lat, lon), in GeoJSON's [lon, lat] order."""
    ring = []
    for k in range(points):
        a = 2 * math.pi * k / points
        r = size * rng.uniform(0.6, 1.0)
        ring.append([lon + r * math.cos(a), lat + r * math.sin(a)])
    return ring + [ring[0]]


def _country(rng):
    """A mainland with a lake, and two islands."""
    return {"type": "MultiPolygon", "coordinates": [
        [_coast(rng, 55, -3, 4, 3000), _coast(rng, 55, -3, 1, 200)],
        [_coast(rng, 61, -1, 0.5, 60)],
        [_coast(rng, 50, 2, 0.3, 4)],
    ]}


def test_the_fast_check_agrees_with_the_plain_one():
    rng = random.Random(1)
    country = _country(rng)
    points = [(rng.uniform(48, 63), rng.uniform(-9, 5)) for _ in range(600)]
    # Exactly level with a border point, and exactly on one: where a wrong
    # grouping of the edges would show first.
    for rings in country["coordinates"]:
        for ring in rings:
            for lon, lat in rng.sample(ring, min(40, len(ring))):
                points += [(lat, lon), (lat, lon + 0.2), (lat, lon - 0.2)]

    got = [main.point_in_area(lat, lon, country) for lat, lon in points]

    assert got == [_plain(lat, lon, country) for lat, lon in points]
    assert any(got) and not all(got)


def test_a_square_a_flat_line_and_an_empty_ring():
    square = {"type": "Polygon", "coordinates": [[[0, 0], [2, 0], [2, 2], [0, 2], [0, 0]]]}
    assert main.point_in_area(1, 1, square)
    assert not main.point_in_area(3, 1, square)
    assert not main.point_in_area(1, 3, square)
    for ring in ([[0, 1], [5, 1], [0, 1]], []):
        assert not main.point_in_area(1, 1, {"type": "Polygon", "coordinates": [ring]})


def test_a_spot_is_not_tested_against_the_whole_border():
    """Counted, not timed, so a slow machine cannot fail it."""
    reads = [0]

    class Point(list):
        def __getitem__(self, i):
            reads[0] += 1
            return super().__getitem__(i)

    ring = [Point(p) for p in _coast(random.Random(2), 55, -3, 4, 20000)]
    country = {"type": "Polygon", "coordinates": [ring]}
    main.point_in_area(55.1, -3, country)      # the first call may prepare the border
    reads[0] = 0

    assert main.point_in_area(55.1, -3, country)

    assert reads[0] < 1000, f"{reads[0]} reads of a 20,000-point border"


def test_home_stops_once_it_has_its_five_spots(monkeypatch):
    """The five best-rated spots inside the border, in order, and no test of the rest."""
    spots = [main.Place(id=i, place_name=f"S{i}", latitude=1.0, longitude=1.0,
                        status="approved", rating=i / 10, num_ratings=3)
             for i in range(1, 41)]
    spots[39].longitude = 9.0                  # the best rated, but over the border
    spots[38].status = "pending"
    square = {"type": "Polygon", "coordinates": [[[0, 0], [2, 0], [2, 2], [0, 2], [0, 0]]]}
    tested = []
    real = main.point_in_area
    monkeypatch.setattr(main, "point_in_area",
                        lambda lat, lon, g: tested.append(lon) or real(lat, lon, g))
    monkeypatch.setattr(main, "geocode_exact_candidates", lambda c: [
        {"bbox": (0, 2, 0, 9), "osm_type": "relation", "osm_id": 1}])
    monkeypatch.setattr(main, "_places_in_bbox", lambda db, b, *options: list(spots))
    monkeypatch.setattr(main, "fetch_area_polygon", lambda t, i: square)

    top = main.top_spots_in_country(None, "Anywhere")

    assert [p.id for p in top] == [38, 37, 36, 35, 34]
    assert len(tested) == 6
