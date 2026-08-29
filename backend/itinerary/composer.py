"""Who decides which places go on which day.

This is the seam where a language model can take over composition — choosing
the grouping, the order and the character of each day — without touching the
part it would be worst at.

    The engine keeps the clock.

Routing, opening hours, travel, buffers, validation and repair stay
deterministic whichever composer ran. A model asked to do hour arithmetic will
produce a confident, wrong answer, and the several hundred tests around
scheduling exist precisely to stop that happening. So a composer returns
"these places, this day, in this order, and here is what the day is about" —
and everything downstream treats that as a proposal to be scheduled, not as a
schedule.

`DeterministicComposer` is the DEFAULT and the permanent fallback, not a
stopgap. With no model configured the planner behaves exactly as it did before
this module existed. That is what makes the AI optional — and free — rather
than a dependency the product cannot run without.

Like the rest of `itinerary/`, this module imports no FastAPI, SQLAlchemy or
Pydantic, and it reaches the network only through an injected callable.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Callable

from .types import Candidate, TripRequirements


@dataclass
class ComposedDay:
    """One day's proposal: which places, in what order, and what it is about.

    Candidates rather than ids on purpose. An id would have to be resolved
    again further down, and that lookup would become a second source of truth
    about what is actually in the trip.
    """

    candidates: list[Candidate] = field(default_factory=list)
    # A short human line — "Old town on foot". None when nobody wrote one;
    # never a caption generated from coordinates, which would be filler
    # dressed up as insight.
    theme: str | None = None


@dataclass
class ComposedPlan:
    days: list[ComposedDay] = field(default_factory=list)
    # How this composition was arrived at, for the plan's own repair log.
    notes: list[str] = field(default_factory=list)


class DeterministicComposer:
    """The default: geographic clustering, exactly as the planner has always
    done it.

    Owns no clustering of its own — `cluster_fn` is injected by plan.py, which
    is where the balancing rules live. This class exists to give that path the
    same shape as the LLM one, so the planner has a single call site rather
    than a branch.
    """

    def __init__(self, cluster_fn: Callable, name_fn: Callable | None = None):
        self._cluster_fn = cluster_fn
        self._name_fn = name_fn

    def compose(self, candidates: list[Candidate], requirements: TripRequirements,
                num_days: int, pace_limit: int) -> ComposedPlan:
        buckets = self._cluster_fn(candidates, num_days, pace_limit)
        return ComposedPlan(days=[
            ComposedDay(candidates=list(b), theme=self._theme_for(b))
            for b in buckets
        ])

    def _theme_for(self, bucket: list[Candidate]) -> str | None:
        """Name the day after where it actually is.

        The day is already a geographic cluster, so its centre has a real
        name -- "Old Town", "Leith" -- which is far more use to a traveller
        than "Day 2". `name_fn` is injected because naming a coordinate means
        a network call, and nothing else in this package reaches the network
        from inside a pure function. No namer, or a namer that does not
        recognise the spot, simply leaves the day unnamed: a missing name is
        never worth failing or delaying a trip for.
        """
        if self._name_fn is None or not bucket:
            return None
        lat = sum(c.lat for c in bucket) / len(bucket)
        lon = sum(c.lon for c in bucket) / len(bucket)
        try:
            name = self._name_fn(lat, lon)
        except Exception:
            return None
        return name.strip() if isinstance(name, str) and name.strip() else None


class LLMComposer:
    """Composition by a language model, with the deterministic path underneath.

    The model is asked to group and order the candidates the ranker already
    chose, and to say what each day is about. It is never asked when anything
    opens, how long anything takes, or how to get between two places.

    Nothing it returns is trusted on its own. The answer is filtered back
    against the candidates that were actually supplied, so a place that does
    not exist cannot become a stop on a real trip, the same place cannot
    appear on two days, and no day can exceed the pace the traveller chose.
    Anything left over — an unreachable model, a slow one, a malformed answer —
    falls back to the deterministic composition rather than failing the trip,
    which is the same rule every other external call in this package follows.
    """

    def __init__(self, cluster_fn: Callable, api_key: str,
                 ask: Callable | None = None):
        self._fallback = DeterministicComposer(cluster_fn)
        self._api_key = api_key
        if ask is not None:
            self._ask = ask

    def compose(self, candidates: list[Candidate], requirements: TripRequirements,
                num_days: int, pace_limit: int) -> ComposedPlan:
        fallback = self._fallback.compose(candidates, requirements, num_days, pace_limit)
        if not candidates:
            return fallback
        try:
            answer = self._ask(candidates, requirements, num_days, pace_limit)
        except Exception as exc:  # noqa: BLE001 -- degrade, never fail
            print(f"[composer] falling back to deterministic: {exc}")
            return fallback

        composed = self._adopt(answer, candidates, num_days, pace_limit)
        if composed is None:
            return fallback
        composed.notes.append("days grouped and described by the trip assistant")
        return composed

    # -- the network boundary ------------------------------------------------

    def _ask(self, candidates, requirements, num_days, pace_limit) -> dict:
        """Send the ranked candidates to the model and return its answer.

        Deliberately the ONLY method here that touches the network, so tests
        replace this one function and exercise everything else for real.

        Not implemented against a live API yet: no model is configured for
        this deployment, the SDK is not a dependency, and a half-written call
        that looked functional would be worse than one that plainly is not.
        The contract is settled, which is the part that was needed — wiring it
        up is a config change and an SDK import, not a redesign.
        """
        raise NotImplementedError(
            "no model client configured; the deterministic composer is used")

    # -- trust nothing -------------------------------------------------------

    def _adopt(self, answer, candidates: list[Candidate], num_days: int,
               pace_limit: int) -> ComposedPlan | None:
        if not isinstance(answer, dict):
            return None
        raw_days = answer.get("days")
        if not isinstance(raw_days, list) or not raw_days:
            return None

        by_id = {c.place_id: c for c in candidates}
        used: set[int] = set()
        days: list[ComposedDay] = []

        for raw in raw_days[:num_days]:
            if not isinstance(raw, dict):
                days.append(ComposedDay())
                continue
            chosen: list[Candidate] = []
            for place_id in (raw.get("place_ids") or []):
                if len(chosen) >= pace_limit:
                    break                      # the traveller's pace is a ceiling
                candidate = by_id.get(place_id)
                if candidate is None or place_id in used:
                    continue                   # invented, or already spoken for
                used.add(place_id)
                chosen.append(candidate)
            theme = raw.get("theme")
            days.append(ComposedDay(
                candidates=chosen,
                theme=theme.strip() if isinstance(theme, str) and theme.strip() else None,
            ))

        # The trip has the days the traveller booked, whatever came back.
        while len(days) < num_days:
            days.append(ComposedDay())
        return ComposedPlan(days=days)


def choose_composer(cluster_fn: Callable, api_key: str | None,
                    name_fn: Callable | None = None) -> DeterministicComposer:
    """The composer this deployment should use.

    No key means the deterministic one, which is the normal case and a
    perfectly good answer — not a degraded mode.
    """
    if api_key and api_key.strip():
        return LLMComposer(cluster_fn=cluster_fn, api_key=api_key.strip())
    return DeterministicComposer(cluster_fn=cluster_fn, name_fn=name_fn)
