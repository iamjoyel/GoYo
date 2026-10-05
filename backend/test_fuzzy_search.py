"""Spec for fuzzy_search.py -- typo-tolerant matching for spot search.

Explore's search used to be token-prefix only: every typed word had to be the
START of a word in the spot's name or a category. "edi cas" found Edinburgh
Castle; "edinbrugh" or "calton hil" with one slip found nothing, and a
traveller reads "No places match your search" as "GoYo has nothing there".

The contract pinned here: everything the old prefix search matched still
matches (and ranks above any typo), a slip within an Elasticsearch-style edit
budget matches, short words stay strict so two letters cannot match half the
map, and every typed word must find something (AND, as before).
"""

import pytest

from fuzzy_search import match, normalize, rank, token_score


# ── normalising ──────────────────────────────────────────────────────────────

def test_words_are_lowercased_and_split_on_anything_that_is_not_a_letter():
    assert normalize("Camera Obscura & World of Illusions") == \
        ["camera", "obscura", "world", "of", "illusions"]
    assert normalize("Dean Village-Edinburgh/Leith") == \
        ["dean", "village", "edinburgh", "leith"]


def test_apostrophes_join_rather_than_split():
    # "King's" splitting into "king" + "s" would let a lone "s" match anything.
    assert normalize("The Real Mary King's Close") == \
        ["the", "real", "mary", "kings", "close"]
    assert normalize("St Giles' Cathedral") == ["st", "giles", "cathedral"]


def test_accents_are_dropped_so_either_spelling_finds_the_place():
    assert normalize("Café Royal") == ["cafe", "royal"]
    assert match("cafe", [("Café Royal", 1.0)]) is not None
    assert match("café", [("Cafe Royal", 1.0)]) is not None


# ── one typed word against one word of a name ────────────────────────────────

def test_an_exact_word_scores_highest_then_a_prefix():
    assert token_score("castle", "castle") == 1.0
    assert 0 < token_score("cas", "castle") < 1.0


def test_a_swapped_pair_is_one_slip():
    assert token_score("edinbrugh", "edinburgh") > 0
    assert token_score("musuem", "museum") > 0


def test_a_missing_or_extra_letter_is_one_slip():
    assert token_score("edinbrgh", "edinburgh") > 0
    assert token_score("casstle", "castle") > 0
    assert token_score("castles", "castle") > 0


def test_a_slip_inside_a_half_typed_word_still_finds_it():
    # Typing "edinbr" on the way to a misspelt "edinbrugh".
    assert token_score("edinbr", "edinburgh") > 0


def test_one_and_two_letter_words_never_match_by_typo():
    assert token_score("st", "sw") == 0
    assert token_score("at", "st") == 0
    assert token_score("st", "street") > 0, "a prefix is still a prefix"


def test_the_edit_budget_grows_with_the_word():
    # 3-5 letters allow one slip, 6+ allow two.
    assert token_score("hlil", "hill") > 0
    assert token_score("hxxl", "hill") == 0
    assert token_score("edinbxxgh", "edinburgh") > 0
    assert token_score("edxxxurgh", "edinburgh") == 0


def test_unrelated_words_do_not_match():
    assert token_score("zoo", "castle") == 0
    assert token_score("beach", "museum") == 0


def test_exact_beats_prefix_beats_typo():
    exact = token_score("castle", "castle")
    prefix = token_score("castle", "castlehill")
    typo = token_score("castle", "cattle")
    assert exact > prefix > typo > 0


# ── a whole query against a spot ─────────────────────────────────────────────

def test_every_typed_word_must_find_something():
    fields = [("Edinburgh Castle", 1.0)]
    assert match("edi cas", fields) is not None, "the old prefix search's case"
    assert match("edinbrugh castel", fields) is not None
    assert match("edinburgh zoo", fields) is None


def test_a_blank_query_asks_nothing():
    assert match("", [("Edinburgh Castle", 1.0)]) is None
    assert match("   ", [("Edinburgh Castle", 1.0)]) is None


def test_a_category_word_matches_but_counts_for_less_than_the_name():
    in_name = match("museum", [("National Museum of Scotland", 1.0),
                               ("Museum", 0.8)])
    in_category = match("museum", [("Surgeons' Hall", 1.0), ("Museum", 0.8)])
    assert in_name is not None and in_category is not None
    assert in_name > in_category


# ── ranking a list ───────────────────────────────────────────────────────────

def _fields(item):
    name, category = item
    return [(name, 1.0), (category, 0.8)]


def test_rank_puts_the_closest_match_first_and_drops_non_matches():
    items = [("Cattle Market", "Market"), ("Castlehill", "Street"),
             ("Edinburgh Castle", "Castle"), ("Arthur's Seat", "Mountain peak")]
    ranked = rank("castle", items, _fields)
    names = [item[0] for item, _score in ranked]
    assert names[0] == "Edinburgh Castle"           # exact word in the name
    assert names.index("Castlehill") < names.index("Cattle Market")
    assert "Arthur's Seat" not in names


def test_rank_keeps_input_order_for_equal_scores():
    items = [("Dean Bridge", "Bridge"), ("Dean Village", "Village")]
    ranked = rank("dean", items, _fields)
    assert [item[0] for item, _s in ranked] == ["Dean Bridge", "Dean Village"]


def test_rank_of_a_blank_query_is_empty():
    assert rank("", [("Edinburgh Castle", "Castle")], _fields) == []


@pytest.mark.parametrize("query", ["calton hil", "musuem", "edinbrugh castel",
                                   "holyrod palace", "scot monument"])
def test_the_typos_a_traveller_actually_makes_find_the_spot(query):
    spots = [("Calton Hill", "Mountain peak"),
             ("National Museum of Scotland", "Museum"),
             ("Edinburgh Castle", "Castle"),
             ("Palace of Holyroodhouse", "Historical landmark"),
             ("Scott Monument", "Historical landmark")]
    assert rank(query, spots, _fields), f"{query!r} found nothing"
