# Retention + the personalised engine — design

## Part 1 · Retention

### What is actually growing

Audited before designing. Two tables have **no cleanup at all** and grow forever:

| Table | Grows by | Today |
|---|---|---|
| `login_events` | one row per app open / sign-in, per device | never deleted |
| `login_codes` | one row per OTP request — garbage the moment `expires_at` passes | never deleted |

And `telemetry_events` keeps **90 days**, where the brief asks for 7–30.

Already handled, left alone: `connect_notifications` (30 d), voice notes (30 d),
deleted accounts (30 d → 5 y ledger).

### What the brief lists that GoYo does not have

Saying so rather than inventing tables to expire:

| Asked for | Reality |
|---|---|
| Search history → 30 days | No server-side search history exists. Search is a query, not a record. |
| Temporary API responses → 1–7 days | No server-side response cache. `login_codes` is the closest real thing and is covered above. |
| Traffic cache → minutes/hours | There is no traffic feed — traffic is a time-of-day *estimate* computed per request (`scheduling.py`). Nothing to cache or expire. |
| Temporary embeddings | No embeddings anywhere in GoYo. |
| Weather cache → 1–24 h | Exists, but as an **in-process dict** (`itinerary/weather.py::_forecast_cache`), not a table. Costs no database space — but it never expires and never caps, so it leaks worker memory. Fixed here anyway: 6 h TTL + size cap. |

### The policies

| Data | Retention | Why |
|---|---|---|
| `login_codes` | **24 h past expiry** | Dead on expiry; the day's grace only exists so "I never got my code" is answerable |
| `login_events` | **90 days** | Deliberately not the brief's 30. This is the device-history *security* screen — "where has my account been signed in" is worth more than a month. Flagged, not silently changed |
| `telemetry_events` | 90 d → **30 days** | The brief's number for debug/log data |
| `audit_logs` | **365 days** | An admin/security trail; a year is the shortest defensible window |
| `generated_itineraries` (unsaved) | **14 days** | Part 2. See the conflict below |
| `llm_requests` | **30 days** | Part 2, the brief's number for AI requests |

### The conflict, and how it resolves

The brief says *"generated unsaved plans → 7–30 days"* and also *"don't delete data we're using
in future"* — while Part 2 requires *"every generated itinerary must be stored ... the corpus the
learning loop reads"*. Those pull opposite ways.

They only conflict if "the plan" and "the signal" are the same object. They are not:

- The **plan JSON** is kilobytes, is only useful for re-rendering a trip nobody saved, and is what
  actually consumes Supabase. → expires at 14 days.
- The **signal** — which places were proposed to whom, and what they did — is tens of bytes, and
  is folded into the preference profile as it arrives. → the profile is permanent, and the raw
  rows expire once they have been folded in.

So: **aggregates and user-owned data persist; everything transient expires.** Nothing the learning
system needs is lost, because the learning system reads the aggregate, not the archive.

### Mechanism

`backend/retention.py` — a declarative table of policies, swept by the maintenance scheduler that
already exists (`run_scheduled_maintenance`, with its multi-worker claim lock). Adding a policy is
one entry, which is the same "extend by adding a row, not by changing the architecture" rule
Part 2 is built on.

---

## Part 2 · The personalised engine

Architecture and decisions are already approved — see the plan file. Recap of what binds:

- **AI is optional and free by default.** `DeterministicComposer` is the default and the permanent
  fallback; `LLMComposer` is the same interface behind `GOYO_LLM_API_KEY`.
- **The engine keeps the clock** — routing, hours, buffers, validation and repair stay
  deterministic whichever composer ran.
- **`saved` is a strong positive. `not saved` is recorded at weight 0 and is never negative.**
- **One `behaviour_events` stream**, extended by adding an `event_type`, never a table.
- Place attributes are **derived from real data with an admin override**, never invented.
- Cold start comes from the travel preferences shipped in Phase A.

Three of the four signals already exist and can be backfilled: `SavedPlace` (the spot-card save),
`PlaceRating`, `PlaceVisit`. `SavedItinerary` is the fourth.

## Order of work

1. Retention (`retention.py`, weather TTL, constants) — self-contained, immediate saving.
2. `behaviour_events` + the four existing signals wired in.
3. Preference engine (`preferences.py`) — pure, EMA-based, gradual.
4. Places enrichment (`place_signals.py`) — derived + admin override.
5. Ranking: `preference_fit` + `prominence` into `scoring.py`.
6. Composer interface + deterministic implementation.
7. `generated_itineraries` / `itinerary_items` persistence, with the retention policy above.

## Risks

- Backfilling events from existing tables must be idempotent, or re-running the migration
  double-counts a user's history and skews the profile.
- `behaviour_events` is new personal data: privacy inventory, policy, and the existing
  account-deletion path (`purge_personal_data`) all have to cover it.
- Retention deletes are irreversible. Every policy needs a test proving it deletes the right rows
  AND leaves the neighbours alone.
