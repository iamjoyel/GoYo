from knowledge.matching import (haversine_km, match_all, match_external_place,
                                name_similarity, normalise_name)
from knowledge.types import ExternalPlace


def _external(name, lat=55.9486, lon=-3.1999, alt=None, source="wikidata",
              external_id="Q1", sitelinks=0):
    return ExternalPlace(name=name, source=source, external_id=external_id,
                         lat=lat, lon=lon, alternative_names=alt or [],
                         sitelink_count=sitelinks)


def _goyo(place_id, name, lat=55.9486, lon=-3.1999, alt=None):
    return {"id": place_id, "name": name, "lat": lat, "lon": lon,
            "alternative_names": alt or []}


class TestNormalisation:
    def test_it_strips_everything_that_is_not_identity(self):
        assert normalise_name("The Royal Mile!") == "mile"
        assert normalise_name("  EDINBURGH   Castle  ") == "edinburgh"
        assert normalise_name("Café Royal") == "cafe"

    def test_a_name_made_only_of_noise_words_does_not_become_empty(self):
        """"The Castle" reduces to nothing under the noise list. An empty
        normalised name would compare equal to every other empty one and match
        indiscriminately, so the plain form is kept instead."""
        assert normalise_name("The Castle") == "the castle"
        assert normalise_name("") == ""
        assert normalise_name(None) == ""

    def test_the_case_the_spec_calls_out(self):
        """"Palace of Holyroodhouse" vs "Holyrood Palace" -- the example given
        as a place that SHOULD match."""
        assert name_similarity(
            "Palace of Holyroodhouse", "Holyrood Palace") >= 0.86


class TestSimilarity:
    def test_identical_after_normalising_is_certain(self):
        assert name_similarity("Edinburgh Castle", "the edinburgh castle") == 1.0

    def test_one_name_containing_the_other_scores_high(self):
        assert name_similarity("Arthur's Seat", "Arthurs Seat, Holyrood") >= 0.9

    def test_unrelated_names_score_low(self):
        assert name_similarity("Edinburgh Castle", "Dean Village") < 0.6

    def test_nothing_to_compare_is_zero_not_a_match(self):
        assert name_similarity(None, "Edinburgh Castle") == 0.0
        assert name_similarity("", "") == 0.0


class TestDistance:
    def test_an_unknown_coordinate_is_never_nearby(self):
        """inf, not 0. A source that gave no coordinates must not match
        everything in the city."""
        assert haversine_km(None, None, 55.9, -3.1) == float("inf")
        assert haversine_km(55.9, -3.1, None, None) == float("inf")

    def test_it_measures_real_ground(self):
        # Edinburgh Castle to Calton Hill, about 1.4 km apart.
        km = haversine_km(55.9486, -3.1999, 55.9547, -3.1824)
        assert 1.0 < km < 1.8


class TestMatching:
    def test_a_recorded_external_id_is_certain(self):
        match = match_external_place(
            _external("Something Renamed", lat=0.0, lon=0.0),
            [_goyo(7, "Edinburgh Castle")],
            known_external_ids={"wikidata:Q1": 7},
        )
        assert match.place_id == 7 and match.confidence == 1.0

    def test_a_strong_name_and_close_coordinates_match(self):
        match = match_external_place(
            _external("Edinburgh Castle"), [_goyo(7, "Edinburgh Castle")])
        assert match.place_id == 7

    def test_an_alternative_name_matches_when_it_is_close_enough(self):
        match = match_external_place(
            _external("Palace of Holyroodhouse",
                      alt=["Holyrood Palace"]),
            [_goyo(9, "Holyrood Palace")])
        assert match.place_id == 9

    def test_the_same_name_far_away_is_a_different_place(self):
        """Two St Giles' churches in one country are two churches. Name alone
        must never match."""
        match = match_external_place(
            _external("St Giles Cathedral", lat=55.9486, lon=-3.1999),
            [_goyo(3, "St Giles Cathedral", lat=51.5074, lon=-0.1278)])
        assert match.place_id is None

    def test_being_nearby_is_not_enough_on_its_own(self):
        """Two unrelated museums on the same street are still two museums."""
        match = match_external_place(
            _external("National Museum of Scotland"),
            [_goyo(4, "Greyfriars Kirkyard")])
        assert match.place_id is None

    def test_an_unknown_place_is_a_candidate_not_a_guess(self):
        match = match_external_place(
            _external("Somewhere New"), [_goyo(1, "Edinburgh Castle")])
        assert match.place_id is None
        assert not match.is_match
        assert match.reason == "not in GoYo yet"


class TestMatchAll:
    def test_two_sources_naming_one_place_do_not_both_claim_it(self):
        """Otherwise the same castle is counted twice in the candidate pool."""
        externals = [
            _external("Edinburgh Castle", external_id="Q1", sitelinks=90),
            _external("Castle of Edinburgh", external_id="Q2", sitelinks=5),
        ]
        matches = match_all(externals, [_goyo(7, "Edinburgh Castle")])
        matched = [m for m in matches if m.is_match]
        assert len(matched) == 1
        # ...and the better-known source is the one that got it.
        assert matched[0].external.external_id == "Q1"

    def test_every_external_place_comes_back_with_a_verdict(self):
        externals = [_external("Edinburgh Castle", external_id="Q1"),
                     _external("Nowhere", external_id="Q2", lat=0.0, lon=0.0)]
        matches = match_all(externals, [_goyo(7, "Edinburgh Castle")])
        assert len(matches) == 2
        assert {m.external.external_id for m in matches} == {"Q1", "Q2"}


class TestFalsePositivesFoundOnLiveData:
    """Every case here matched wrongly against the real Edinburgh data. A
    false match hides a place the traveller could have seen behind a name that
    is not its own, which is worse than not matching at all."""

    def test_a_short_word_inside_a_longer_one_is_not_a_match(self):
        """"scott" sits inside "scottish portrait", so Scottish National
        Portrait Gallery matched Scott Monument 0.35 km away."""
        assert name_similarity(
            "Scottish National Portrait Gallery", "Scott Monument") < 0.90
        match = match_external_place(
            _external("Scottish National Portrait Gallery",
                      lat=55.9536, lon=-3.1929),
            [_goyo(17, "Scott Monument", lat=55.9522, lon=-3.1936)])
        assert match.place_id is None

    def test_containment_still_works_where_it_should(self):
        """The fix must not cost the case it was there for: "holyrood" is most
        of "holyroodhouse", and that match is the one the spec asks for."""
        assert name_similarity(
            "Palace of Holyroodhouse", "Holyrood Palace") >= 0.90

    def test_an_alternative_name_is_never_compared_against_its_own_side(self):
        """Comparing an external alt name to the external's own name scores
        ~1.0 by definition, which made every place inside the alt-name radius
        a match -- St Margaret's matched Camera Obscura, Museum of Edinburgh
        matched Dunbars Close."""
        match = match_external_place(
            _external("St Margaret's", lat=55.9500, lon=-3.1900,
                      alt=["Saint Margarets Chapel"]),
            [_goyo(8, "Camera Obscura & World of Illusions",
                   lat=55.9490, lon=-3.1930)])
        assert match.place_id is None, match.reason
