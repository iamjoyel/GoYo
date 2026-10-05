"""Typo-tolerant matching for spot search.

Explore's search used to be token-prefix only, done on the phone: every typed
word had to be the START of a word in the spot's name or a category. "edi cas"
found Edinburgh Castle, but one slip -- "edinbrugh", "calton hil" mistyped as
"calton hlil", "musuem" -- found nothing, and an empty list reads to a
traveller as "GoYo has nothing here".

So a typed word now matches a word of the spot when it is:

  exact                      1.0
  a prefix of it             0.9   (everything the old search matched)
  within the edit budget     0.8 - 0.1 per edit
  ...of the word's start     0.7 - 0.1 per edit   ("edinbr" -> Edinburgh)

The edit budget is Elasticsearch's "AUTO" fuzziness, the de facto standard for
how forgiving a search box should be: no slip in one- or two-letter words
(otherwise "st" matches half the map), one in three to five letters, two
beyond. Distance is optimal string alignment, so a swapped pair ("brugh" for
"burgh") costs one edit, not two.

Every typed word must still find something (AND, as before), and the spot's
score is the mean of its words' best scores, each weighted by the field it hit
-- a word in the name counts for more than one in a category.

Pure: strings in, scores out. No FastAPI or SQLAlchemy, like place_signals.py;
the route that feeds it the places lives in main.py.
"""

from __future__ import annotations

import re
import unicodedata
from functools import lru_cache
from typing import Callable, Iterable, List, Optional, Sequence, Tuple, TypeVar

T = TypeVar("T")

# Tuning. The tests pin the ordering (exact > prefix > typo), never these
# exact values, so they can be retuned without a test rewrite.
EXACT = 1.0
PREFIX = 0.9
TYPO = 0.8
TYPO_PREFIX = 0.7
PER_EDIT = 0.1

_APOSTROPHES = ("'", "’", "`", "´")
_SPLIT = re.compile(r"[\W_]+")


def normalize(text) -> List[str]:
    """Lowercase words with accents dropped: "Café Royal" -> [cafe, royal].

    Apostrophes join rather than split ("King's" -> "kings"): a lone "s" left
    behind would prefix-match every word starting with s.
    """
    if not text:
        return []
    return list(_words(str(text)))


# Every search re-reads the same few hundred spot names and category names,
# once per typing pause per traveller; normalising each only once keeps the
# per-request cost to the scoring itself.
@lru_cache(maxsize=8192)
def _words(text: str) -> Tuple[str, ...]:
    s = unicodedata.normalize("NFKD", text)
    s = "".join(ch for ch in s if not unicodedata.combining(ch)).casefold()
    for mark in _APOSTROPHES:
        s = s.replace(mark, "")
    return tuple(t for t in _SPLIT.split(s) if t)


def _edit_budget(length: int) -> int:
    if length <= 2:
        return 0
    return 1 if length <= 5 else 2


def _osa_distance(a: str, b: str, limit: int) -> int:
    """Optimal string alignment distance, or limit + 1 once it cannot fit."""
    if abs(len(a) - len(b)) > limit:
        return limit + 1
    prev2: List[int] = []
    prev = list(range(len(b) + 1))
    for i in range(1, len(a) + 1):
        cur = [i] + [0] * len(b)
        for j in range(1, len(b) + 1):
            cost = 0 if a[i - 1] == b[j - 1] else 1
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            if (i > 1 and j > 1 and a[i - 1] == b[j - 2]
                    and a[i - 2] == b[j - 1]):
                cur[j] = min(cur[j], prev2[j - 2] + 1)
        if min(cur) > limit:
            return limit + 1
        prev2, prev = prev, cur
    return prev[-1]


def token_score(q: str, t: str) -> float:
    """How well one typed word `q` matches one word `t` of a spot (0 = not)."""
    if not q or not t:
        return 0.0
    if q == t:
        return EXACT
    if t.startswith(q):
        return PREFIX
    budget = _edit_budget(len(q))
    if budget == 0:
        return 0.0
    d = _osa_distance(q, t, budget)
    if d <= budget:
        return TYPO - PER_EDIT * d
    if len(t) > len(q):
        d = _osa_distance(q, t[:len(q)], budget)
        if d <= budget:
            return TYPO_PREFIX - PER_EDIT * d
    return 0.0


def _match_tokens(q_tokens: Sequence[str],
                  fields: Iterable[Tuple[str, float]]) -> Optional[float]:
    field_tokens = [(_words(str(text)), weight) for text, weight in fields if text]
    total = 0.0
    for q in q_tokens:
        best = max((token_score(q, t) * weight
                    for tokens, weight in field_tokens for t in tokens),
                   default=0.0)
        if best <= 0:
            return None
        total += best
    return total / len(q_tokens)


def match(query: str, fields: Iterable[Tuple[str, float]]) -> Optional[float]:
    """Score `query` against a spot's `(text, weight)` fields, or None.

    None when the query is blank or any typed word finds nothing.
    """
    q_tokens = normalize(query)
    if not q_tokens:
        return None
    return _match_tokens(q_tokens, fields)


def rank(query: str, items: Iterable[T],
         fields_of: Callable[[T], Iterable[Tuple[str, float]]]
         ) -> List[Tuple[T, float]]:
    """The items `query` matches, best first; equal scores keep input order,
    so a caller that pre-sorts (by rating, say) gets that as the tie-break."""
    q_tokens = normalize(query)
    if not q_tokens:
        return []
    scored = []
    for item in items:
        score = _match_tokens(q_tokens, fields_of(item))
        if score is not None:
            scored.append((item, score))
    scored.sort(key=lambda pair: -pair[1])
    return scored
