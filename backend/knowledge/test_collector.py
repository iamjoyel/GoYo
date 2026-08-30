import json

import pytest

from knowledge import collector
from knowledge.scoring import (blend_weights, final_candidate_score,
                               online_importance_score)
from knowledge.types import ExternalPlace

_BBOX = (55.85, 56.02, -3.45, -3.05)


class _Cache:
    def __init__(self, seeded=None):
        self.store = dict(seeded or {})
        self.writes = 0

    def get(self, key):
        return self.store.get(key)

    def put(self, key, places):
        self.writes += 1
        self.store[key] = (places, 1000.0)


def _one_place_response(name="Edinburgh Castle"):
    def http_get(url):
        return json.dumps({"results": {"bindings": [{
            "item": {"value": "http://www.wikidata.org/entity/Q42"},
            "itemLabel": {"value": name},
            "coord": {"value": "Point(-3.1999 55.9486)"},
            "class": {"value": "http://www.wikidata.org/entity/Q23413"},
            "sitelinks": {"value": "57"},
        }]}}).encode()
    return http_get


@pytest.fixture(autouse=True)
def _enabled(monkeypatch):
    monkeypatch.delenv("GOYO_KNOWLEDGE_ENABLED", raising=False)


class TestSwitch:
    def test_one_environment_variable_turns_the_whole_layer_off(self, monkeypatch):
        """The requirement is that this can be disabled without breaking Quick
        Build, so "off" must mean no call is made at all."""
        def must_not_be_called(url):
            raise AssertionError("the collector ran while disabled")

        for value in ("0", "false", "no", "off", "OFF"):
            monkeypatch.setenv("GOYO_KNOWLEDGE_ENABLED", value)
            assert collector.collect("Edinburgh", _BBOX,
                                     http_get=must_not_be_called) == []
        monkeypatch.setenv("GOYO_KNOWLEDGE_ENABLED", "1")
        assert collector.is_enabled()


class TestCache:
    def test_the_second_traveller_to_ask_pays_nothing(self):
        cache = _Cache()
        calls = []

        def counting(url):
            calls.append(url)
            return _one_place_response()(url)

        first = collector.collect("Edinburgh", _BBOX, cache=cache,
                                  http_get=counting, now=lambda: 1000.0)
        calls.clear()
        second = collector.collect("Edinburgh", _BBOX, cache=cache,
                                   http_get=counting, now=lambda: 1000.0)
        assert len(first) == len(second) == 1
        # The point is that the SECOND traveller pays nothing. The first may
        # walk the sitelink-floor ladder more than once.
        assert calls == []

    def test_the_same_city_typed_differently_is_the_same_city(self):
        cache = _Cache()
        collector.collect("Edinburgh", _BBOX, cache=cache,
                          http_get=_one_place_response(), now=lambda: 1000.0)
        calls = []

        def counting(url):
            calls.append(url)
            return _one_place_response()(url)

        collector.collect("  edinburgh ", _BBOX, cache=cache,
                          http_get=counting, now=lambda: 1000.0)
        assert calls == []

    def test_a_stale_entry_is_refetched(self):
        cache = _Cache()
        collector.collect("Edinburgh", _BBOX, cache=cache,
                          http_get=_one_place_response(), now=lambda: 0.0)
        calls = []

        def counting(url):
            calls.append(url)
            return _one_place_response("Refreshed")(url)

        places = collector.collect("Edinburgh", _BBOX, cache=cache,
                                   http_get=counting,
                                   now=lambda: 60 * 24 * 3600.0)
        assert calls, "a stale entry must be refetched"
        assert places[0].name == "Refreshed"

    def test_a_cache_that_misbehaves_costs_speed_not_the_trip(self):
        class Broken:
            def get(self, key):
                raise RuntimeError("cache down")

            def put(self, key, places):
                raise RuntimeError("cache down")

        places = collector.collect("Edinburgh", _BBOX, cache=Broken(),
                                   http_get=_one_place_response())
        assert len(places) == 1


class TestFailure:
    def test_a_dead_source_returns_nothing_rather_than_raising(self):
        def explodes(url):
            raise OSError("no network")

        assert collector.collect("Edinburgh", _BBOX, http_get=explodes) == []

    def test_yesterdays_knowledge_beats_none(self):
        """A source having a bad afternoon must not empty a destination that
        was working this morning."""
        known = [ExternalPlace(name="Edinburgh Castle", source="wikidata",
                               external_id="Q42", lat=55.9, lon=-3.1)]
        cache = _Cache({"edinburgh": (known, 0.0)})

        def explodes(url):
            raise OSError("no network")

        places = collector.collect("Edinburgh", _BBOX, cache=cache,
                                   http_get=explodes,
                                   now=lambda: 60 * 24 * 3600.0)
        assert [p.name for p in places] == ["Edinburgh Castle"]


class TestImportanceScore:
    def _place(self, **kwargs):
        base = dict(name="X", source="wikidata", external_id="Q1",
                    lat=55.9, lon=-3.1, description="a place",
                    category="castle", sitelink_count=50)
        base.update(kwargs)
        return ExternalPlace(**base)

    def test_a_widely_documented_place_scores_above_an_obscure_one(self):
        assert (online_importance_score(self._place(sitelink_count=90))
                > online_importance_score(self._place(sitelink_count=3)))

    def test_no_sitelinks_is_unmeasured_not_worthless(self):
        """A place Wikidata has no articles for is unmeasured. Scoring it at
        the bottom would bury places that are simply less documented in
        English."""
        unmeasured = online_importance_score(self._place(sitelink_count=0))
        assert 0.4 < unmeasured < 0.9

    def test_a_bare_record_scores_below_a_described_one(self):
        rich = online_importance_score(self._place())
        bare = online_importance_score(
            self._place(description=None, category=None, lat=None, lon=None))
        assert rich > bare

    def test_it_always_lands_between_zero_and_one(self):
        for count in (0, 1, 500, -5):
            score = online_importance_score(self._place(sitelink_count=count))
            assert 0.0 <= score <= 1.0


class TestBlend:
    def test_goyo_carries_most_of_the_weight_by_default(self, monkeypatch):
        monkeypatch.delenv("GOYO_KNOWLEDGE_GOYO_WEIGHT", raising=False)
        monkeypatch.delenv("GOYO_KNOWLEDGE_ONLINE_WEIGHT", raising=False)
        goyo, online = blend_weights()
        assert goyo == pytest.approx(0.70)
        assert online == pytest.approx(0.30)

    def test_the_weights_are_configurable_and_always_normalise(self, monkeypatch):
        monkeypatch.setenv("GOYO_KNOWLEDGE_GOYO_WEIGHT", "2")
        monkeypatch.setenv("GOYO_KNOWLEDGE_ONLINE_WEIGHT", "2")
        goyo, online = blend_weights()
        assert goyo == pytest.approx(0.5) and online == pytest.approx(0.5)

    def test_nonsense_weights_fall_back_rather_than_crash(self, monkeypatch):
        monkeypatch.setenv("GOYO_KNOWLEDGE_GOYO_WEIGHT", "not a number")
        goyo, online = blend_weights()
        assert goyo == pytest.approx(0.70)

    def test_a_missing_side_is_carried_by_the_other_not_penalised(self):
        """A place GoYo has no quality signal for must not be pushed down for
        it, and neither must one the open data has never heard of."""
        assert final_candidate_score(None, 0.8) == pytest.approx(0.8)
        assert final_candidate_score(0.8, None) == pytest.approx(0.8)
        assert final_candidate_score(None, None) == 0.0

    def test_it_blends_when_both_sides_are_known(self, monkeypatch):
        monkeypatch.delenv("GOYO_KNOWLEDGE_GOYO_WEIGHT", raising=False)
        monkeypatch.delenv("GOYO_KNOWLEDGE_ONLINE_WEIGHT", raising=False)
        assert final_candidate_score(1.0, 0.0) == pytest.approx(0.70)
        assert final_candidate_score(0.0, 1.0) == pytest.approx(0.30)


class TestPoolBudget:
    def test_the_pool_takes_the_best_few_dozen_not_everything(self):
        """Unbounded, 160 Edinburgh candidates turned a 1.8-second plan into a
        96-second one and dragged a day's cluster ten kilometres out to
        Lasswade -- clustering groups by position, so an outlying candidate
        pulls a day toward it whether or not it is ever chosen."""
        import knowledge_pipeline
        assert 0 < knowledge_pipeline._MAX_POOL_CANDIDATES <= 60


class TestCandidateGeography:
    def test_a_discovered_place_far_from_the_catalogue_is_left_out(self):
        """Days are grouped by POSITION, so a scatter of outlying candidates
        makes clustering build a day centred on them, and that day then picks
        the best of a bucket containing nothing else. A three-day Edinburgh
        trip came back as Barnbougle, Deep Sea World, Bavelaw, Melville, the
        Mining Museum and Roslin -- 146 km, with Edinburgh Castle and Holyrood
        nowhere on it -- and stayed that way after ranking was corrected.
        """
        import knowledge_pipeline

        # GoYo's Edinburgh places sit around the city centre.
        centre = knowledge_pipeline._catalogue_centre([
            {"lat": 55.9486, "lon": -3.1999},
            {"lat": 55.9533, "lon": -3.1883},
        ])
        assert centre is not None

        from knowledge.matching import haversine_km
        # Deep Sea World, North Queensferry -- inside the requested bbox and
        # 13 km from anything the traveller asked for.
        assert haversine_km(centre[0], centre[1], 56.0053, -3.3861) > \
            knowledge_pipeline._MAX_CANDIDATE_KM
        # Calton Hill is comfortably inside.
        assert haversine_km(centre[0], centre[1], 55.9547, -3.1824) < \
            knowledge_pipeline._MAX_CANDIDATE_KM

    def test_an_empty_catalogue_does_not_reject_everything(self):
        """With no GoYo places to centre on there is nothing to be far FROM,
        and dropping every candidate would leave the trip empty."""
        import knowledge_pipeline
        assert knowledge_pipeline._catalogue_centre([]) is None


class TestRecordingCost:
    """_record runs on EVERY quick build, not only on a cache miss."""

    def test_it_does_not_query_once_per_discovered_place(self):
        """One SELECT per external place meant ~170 round trips to Supabase on
        every single quick build -- the bulk of what a "cached" 1.8-second
        plan actually spent. The number of queries must not grow with the
        number of places."""
        import knowledge_pipeline
        from knowledge.types import ExternalPlace, PlaceMatch

        queries = []

        class _Query:
            def filter(self, *a, **k):
                return self

            def all(self):
                return []

            def first(self):
                return None

        class _Db:
            def query(self, model):
                queries.append(model)
                return _Query()

            def add(self, row):
                pass

            def commit(self):
                pass

        class _Model:
            def __init__(self, **kwargs):
                pass

        models = {"PlaceExternalSource": _Model,
                  "PlaceImportCandidate": _Model}

        matches = [
            PlaceMatch(
                ExternalPlace(name=f"P{i}", source="wikidata",
                              external_id=f"Q{i}", lat=55.9, lon=-3.1,
                              category="castle", sitelink_count=40),
                place_id=None, confidence=0.0, reason="new")
            for i in range(120)
        ]
        knowledge_pipeline._record(_Db(), models, matches,
                                   known_external_ids={})

        assert len(queries) <= 2, (
            f"{len(queries)} queries for 120 places -- this must not scale "
            "with the number of places")
