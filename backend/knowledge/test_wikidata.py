import json

from knowledge.wikidata import _parse_point, build_query, fetch_places

_BBOX = (55.85, 56.02, -3.45, -3.05)


def _binding(qid="Q42", label="Edinburgh Castle",
             point="Point(-3.1999 55.9486)", cls="Q23413",
             description="castle in Edinburgh", sitelinks="90", alts="Castle Rock"):
    row = {
        "item": {"value": f"http://www.wikidata.org/entity/{qid}"},
        "itemLabel": {"value": label},
        "class": {"value": f"http://www.wikidata.org/entity/{cls}"},
        "sitelinks": {"value": sitelinks},
        "itemAltLabel": {"value": alts},
    }
    if point is not None:
        row["coord"] = {"value": point}
    if description is not None:
        row["itemDescription"] = {"value": description}
    return row


def _responder(rows):
    def http_get(url):
        assert "query.wikidata.org" in url
        return json.dumps({"results": {"bindings": rows}}).encode("utf-8")
    return http_get


class TestPointParsing:
    def test_wkt_is_longitude_first(self):
        """The easiest way to put a castle in the sea."""
        assert _parse_point("Point(-3.1999 55.9486)") == (55.9486, -3.1999)

    def test_nonsense_is_no_coordinate_rather_than_a_wrong_one(self):
        for bad in [None, "", "Point()", "Point(a b)", "55.9,-3.1",
                    "Point(-3.1999)", "Point(999 999)"]:
            assert _parse_point(bad) == (None, None), bad


class TestQuery:
    def test_the_box_is_built_corner_to_corner(self):
        query = build_query(*_BBOX)
        assert 'cornerSouthWest "Point(-3.45 55.85)"' in query
        assert 'cornerNorthEast "Point(-3.05 56.02)"' in query
        assert "LIMIT" in query

    def test_it_never_asks_for_data_wikidata_cannot_be_trusted_on(self):
        """Opening hours, ratings and visit durations are exactly the fields
        that would become wrong facts on a traveller's screen."""
        query = build_query(*_BBOX).lower()
        for forbidden in ("opening", "hours", "rating", "duration", "price"):
            assert forbidden not in query


class TestFetch:
    def test_a_normal_row_becomes_a_place(self):
        places = fetch_places(_BBOX, http_get=_responder([_binding()]))
        assert len(places) == 1
        place = places[0]
        assert place.name == "Edinburgh Castle"
        assert place.external_id == "Q42"
        assert place.source == "wikidata"
        assert (place.lat, place.lon) == (55.9486, -3.1999)
        assert place.category == "castle"
        assert place.sitelink_count == 90
        assert place.alternative_names == ["Castle Rock"]

    def test_an_unlabelled_item_is_dropped_not_shown_as_its_q_number(self):
        """Wikidata returns the Q-number as the label when there is no English
        one. That is an id, not a name, and must never reach a screen."""
        assert fetch_places(_BBOX, http_get=_responder([
            _binding(qid="Q99", label="Q99")])) == []

    def test_one_bad_row_does_not_cost_the_others(self):
        rows = [{"item": None}, _binding(qid="Q7", label="Calton Hill")]
        places = fetch_places(_BBOX, http_get=_responder(rows))
        assert [p.name for p in places] == ["Calton Hill"]

    def test_a_place_with_no_coordinates_is_still_returned_with_none(self):
        """Not invented, not dropped -- matching.py refuses to match a place
        with no coordinates, which is the correct outcome."""
        places = fetch_places(_BBOX, http_get=_responder([_binding(point=None)]))
        assert (places[0].lat, places[0].lon) == (None, None)

    def test_every_kind_of_failure_means_the_same_thing(self):
        """An unreachable endpoint, a rate-limit page, a timeout, a body that
        is not the expected shape -- all mean "no online knowledge right now",
        and the trip is built from GoYo's own places exactly as before."""
        def explodes(url):
            raise OSError("wikidata unreachable")

        def html(url):
            return b"<html>429 Too Many Requests</html>"

        def wrong_shape(url):
            return json.dumps({"results": {"bindings": "not a list"}}).encode()

        for getter in (explodes, html, wrong_shape):
            assert fetch_places(_BBOX, http_get=getter) == []


def test_only_types_worth_visiting_are_asked_for():
    """Dropping the type filter and keeping only a sitelink threshold returned
    272 Edinburgh places -- including Midlothian, the Eurovision Song Contest
    1972 and a knighted penguin. Notable things with coordinates are not
    places to visit, so the query names the types it wants."""
    query = build_query(*_BBOX)
    values = query[query.index("VALUES ?class {") + len("VALUES ?class {"):]
    values = values[:values.index("}")]
    # A VALUES block is space-separated; NOT IN's list is comma-separated, and
    # getting that backwards is a 400 the endpoint reports as a bare page.
    assert "," not in values
    assert all(part.startswith("wd:Q") for part in values.split())
    # Joined on DIRECT P31: the transitive closure over the same classes is
    # what the endpoint answered 429 to.
    assert "wdt:P31/wdt:P279*" not in query
    assert "?item wdt:P31 ?class ." in query


def test_a_place_repeated_once_per_type_is_collapsed_to_one():
    """Edinburgh Castle arrives as castle, museum, archaeological site and
    untyped. It is one castle."""
    rows = [
        _binding(qid="Q42", cls="Q999"),          # unrecognised type
        _binding(qid="Q42", cls="Q23413"),        # castle
        _binding(qid="Q42", cls="Q33506"),        # museum
    ]
    places = fetch_places(_BBOX, http_get=_responder(rows))
    assert len(places) == 1
    # ...and it kept a type this package actually understands.
    assert places[0].category in {"castle", "museum"}
