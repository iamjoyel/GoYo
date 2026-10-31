"""The expensive and abusable endpoints ration whoever calls them.

Security audit 2026-10-31, finding 11. Trip planning (unauthenticated, and it fans
out to Nominatim, OSRM and Overpass), the three place-search routes (Nominatim and
Photon), support messages and the two unauthenticated sinks, feedback and telemetry,
had no limit, or one an attacker steps round by changing address. The risks are a ban
from the free map services, a saturated thread pool and a database that fills.

Now: planning and the place searches count a signed-in caller by account and anyone
else by address (an IPv6 address by its /64, since one connection owns 2**64 of
them); planning also has one budget across everybody; support messages are limited
per account in a burst and per day; feedback has one cap across all addresses; and
telemetry has a budget of stored bytes per hour across all addresses, because a
single address could otherwise write about 30 MB a minute into a 21 MB database.

Every limit is lowered here so a test needs a handful of calls, not a hundred. Real
traffic is nowhere near any of them: a month of production holds 8 feedback messages,
1 support message and at most 22 KB of telemetry text in its busiest hour.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_rate_limits.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

ALICE = "alice@example.com"
BOB = "bob@example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _from(ip):
    """A client whose requests arrive from `ip`."""
    return TestClient(main.app, client=(ip, 40000))


client = _from("198.51.100.1")


def _auth(email):
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _wipe():
    db = main.SessionLocal()
    for model in (main.SupportMessage, main.AppFeedback, main.TelemetryEvent, main.User):
        db.query(model).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    main.AccessGuardMiddleware._auth_hits.clear()
    main._FEEDBACK_HITS.clear()
    main._TELEMETRY_HITS.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _user(email):
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=email.split("@")[0], email=email, password="x",
                         role="User", status="Active", joined="2026-01-01"))
        db.commit()
    finally:
        db.close()


def _count(model):
    db = main.SessionLocal()
    try:
        return db.query(model).count()
    finally:
        db.close()


# -- which address a limiter counts --------------------------------------------

def test_an_ipv4_address_is_counted_as_itself():
    assert main._ip_bucket("203.0.113.7") == "203.0.113.7"


def test_the_whole_64_of_an_ipv6_address_is_one_caller():
    a = main._ip_bucket("2001:db8:0:1::1")
    assert a == main._ip_bucket("2001:db8:0:1:ffff:ffff:ffff:ffff")
    assert a != main._ip_bucket("2001:db8:0:2::1")


def test_an_ipv4_mapped_ipv6_address_is_the_ipv4_one():
    assert main._ip_bucket("::ffff:203.0.113.7") == "203.0.113.7"


def test_a_missing_or_malformed_address_does_not_raise():
    assert main._ip_bucket(None) == "?"
    assert main._ip_bucket("testclient") == "testclient"


def test_an_ipv6_address_with_a_scope_id_does_not_raise():
    # A link-local address can arrive as fe80::1%eth0. Every caller of this runs on the
    # request path, where an exception is a 500.
    assert main._ip_bucket("fe80::1%eth0") == main._ip_bucket("fe80::2")


# -- trip planning -------------------------------------------------------------
# An empty payload fails validation at once (400), so these never reach the planner's
# network calls; what is being counted is the request, whatever becomes of it.

def _plan(c=None, headers=None):
    return (c or client).post("/api/app/itinerary/plan", json={}, headers=headers or {})


def test_a_guest_is_limited_per_address(monkeypatch):
    monkeypatch.setattr(main, "_PLAN_IP_LIMIT", 3, raising=False)
    assert [_plan().status_code for _ in range(3)] == [400, 400, 400]
    r = _plan()
    assert r.status_code == 429, r.text
    assert int(r.headers["retry-after"]) > 0
    assert _plan(_from("198.51.100.2")).status_code == 400      # someone else is fine


def test_a_signed_in_caller_is_counted_by_account_not_by_address(monkeypatch):
    _user(ALICE)
    _user(BOB)
    monkeypatch.setattr(main, "_PLAN_ACCOUNT_LIMIT", 2, raising=False)
    monkeypatch.setattr(main, "_PLAN_IP_LIMIT", 50, raising=False)
    assert [_plan(headers=_auth(ALICE)).status_code for _ in range(2)] == [400, 400]
    assert _plan(headers=_auth(ALICE)).status_code == 429
    # Same address, different people: a carrier NAT must not put them in one bucket.
    assert _plan(headers=_auth(BOB)).status_code == 400
    assert _plan().status_code == 400


def test_planning_has_one_budget_across_every_address(monkeypatch):
    monkeypatch.setattr(main, "_PLAN_GLOBAL_LIMIT", 3, raising=False)
    statuses = [_plan(_from(f"198.51.100.{i}")).status_code for i in range(10, 14)]
    assert statuses == [400, 400, 400, 429]


def test_a_refused_plan_never_reaches_the_planner(monkeypatch):
    calls = []
    real = main.build_requirements
    monkeypatch.setattr(main, "build_requirements",
                        lambda payload: calls.append(payload) or real(payload))
    monkeypatch.setattr(main, "_PLAN_IP_LIMIT", 2, raising=False)
    for _ in range(5):
        _plan()
    assert len(calls) == 2


# -- the place searches (Nominatim and Photon behind all three) -----------------
# Each of these fails validation at once without touching the network.

_SEARCHES = [
    "/api/app/geocode?q=x",
    "/api/app/areas/search?q=x",
    "/api/app/places/search?location=x&unit=bad",
]


@pytest.mark.parametrize("path", _SEARCHES)
def test_each_place_search_is_limited_per_address(monkeypatch, path):
    monkeypatch.setattr(main, "_GEO_IP_LIMIT", 3, raising=False)
    assert [client.get(path).status_code for _ in range(3)] == [400, 400, 400]
    assert client.get(path).status_code == 429
    assert _from("198.51.100.2").get(path).status_code == 400


def test_the_three_place_searches_share_one_allowance(monkeypatch):
    monkeypatch.setattr(main, "_GEO_IP_LIMIT", 3, raising=False)
    for path in _SEARCHES:
        assert client.get(path).status_code == 400
    for path in _SEARCHES:
        assert client.get(path).status_code == 429


def test_a_signed_in_search_is_counted_by_account(monkeypatch):
    _user(ALICE)
    monkeypatch.setattr(main, "_GEO_ACCOUNT_LIMIT", 2, raising=False)
    monkeypatch.setattr(main, "_GEO_IP_LIMIT", 50, raising=False)
    path = _SEARCHES[0]
    assert [client.get(path, headers=_auth(ALICE)).status_code
            for _ in range(2)] == [400, 400]
    assert client.get(path, headers=_auth(ALICE)).status_code == 429
    assert client.get(path).status_code == 400                  # the address is not spent


# -- support messages ----------------------------------------------------------

def _support(email, text="hello", headers="own"):
    headers = _auth(email) if headers == "own" else headers
    return client.post("/api/app/support/messages",
                       json={"email": email, "text": text}, headers=headers)


def test_a_burst_of_support_messages_is_cut_off_and_not_stored(monkeypatch):
    _user(ALICE)
    monkeypatch.setattr(main, "_SUPPORT_BURST_LIMIT", 3, raising=False)
    assert [_support(ALICE).status_code for _ in range(3)] == [200, 200, 200]
    r = _support(ALICE)
    assert r.status_code == 429, r.text
    assert _count(main.SupportMessage) == 3


def test_a_days_worth_of_support_messages_is_capped(monkeypatch):
    _user(ALICE)
    monkeypatch.setattr(main, "_SUPPORT_BURST_LIMIT", 100, raising=False)
    monkeypatch.setattr(main, "_SUPPORT_DAY_LIMIT", 2, raising=False)
    assert [_support(ALICE).status_code for _ in range(2)] == [200, 200]
    assert _support(ALICE).status_code == 429
    assert _count(main.SupportMessage) == 2


def test_one_accounts_support_limit_is_not_anothers(monkeypatch):
    _user(ALICE)
    _user(BOB)
    monkeypatch.setattr(main, "_SUPPORT_BURST_LIMIT", 1, raising=False)
    assert _support(ALICE).status_code == 200
    assert _support(ALICE).status_code == 429
    assert _support(BOB).status_code == 200


def test_strangers_cannot_spend_someone_elses_support_allowance(monkeypatch):
    # The limiter sits behind the ownership check. Counting first would let anybody who
    # knows an address lock that person out of support by posting in their name.
    _user(ALICE)
    monkeypatch.setattr(main, "_SUPPORT_BURST_LIMIT", 2, raising=False)
    for _ in range(6):
        assert _support(ALICE, headers={}).status_code == 401
        assert _support(ALICE, headers=_auth(BOB)).status_code == 401
    assert _support(ALICE).status_code == 200


# -- feedback ------------------------------------------------------------------

def _feedback(c=None):
    return (c or client).post("/api/app/feedback", json={"kind": "bug", "text": "it broke"})


def test_feedback_has_one_cap_across_every_address(monkeypatch):
    monkeypatch.setattr(main, "_FEEDBACK_GLOBAL_LIMIT", 3, raising=False)
    statuses = [_feedback(_from(f"198.51.100.{i}")).status_code for i in range(10, 14)]
    assert statuses == [200, 200, 200, 429]
    assert _count(main.AppFeedback) == 3


def test_feedback_counts_an_ipv6_64_as_one_address(monkeypatch):
    monkeypatch.setattr(main, "_FEEDBACK_LIMIT", 2, raising=False)
    assert _feedback(_from("2001:db8:0:1::1")).status_code == 200
    assert _feedback(_from("2001:db8:0:1::2")).status_code == 200
    # A third address in the same /64 is the same connection, not a fresh allowance.
    assert _feedback(_from("2001:db8:0:1::3")).status_code == 429
    assert _feedback(_from("2001:db8:0:2::1")).status_code == 200


# -- telemetry -----------------------------------------------------------------

def _event(stack_len=0):
    return {"kind": "error", "name": "Boom", "message": "m", "stack": "s" * stack_len}


def _telemetry(events, c=None):
    return (c or client).post("/api/app/telemetry",
                              json={"install_id": "install-1", "events": events})


def test_telemetry_stops_storing_once_the_hourly_budget_is_spent(monkeypatch):
    monkeypatch.setattr(main, "_TELEMETRY_BUDGET_BYTES", 5000, raising=False)
    assert _telemetry([_event(2000), _event(2000)]).json()["accepted"] == 2
    r = _telemetry([_event(2000)], _from("198.51.100.2"))      # another address
    assert r.status_code == 429, r.text
    assert _count(main.TelemetryEvent) == 2


def test_a_refused_batch_spends_nothing(monkeypatch):
    monkeypatch.setattr(main, "_TELEMETRY_BUDGET_BYTES", 5000, raising=False)
    assert _telemetry([_event(2000), _event(2000)]).status_code == 200
    assert _telemetry([_event(2000)]).status_code == 429
    # What is left is still there for a small batch.
    assert _telemetry([_event(0)]).json()["accepted"] == 1


def test_the_telemetry_budget_renews_when_the_hour_turns(monkeypatch):
    monkeypatch.setattr(main, "_TELEMETRY_BUDGET_BYTES", 3000, raising=False)
    assert _telemetry([_event(2500)]).status_code == 200
    assert _telemetry([_event(2500)]).status_code == 429
    main._RATE_STORES["telemetry_bytes"]["*"][0] -= 3601
    assert _telemetry([_event(2500)]).status_code == 200


def test_ordinary_telemetry_is_nowhere_near_the_budget():
    # What a device sends: a flush of twenty events, a stack on the odd one.
    batch = [_event(0) for _ in range(19)] + [_event(1500)]
    for i in range(10):
        r = _telemetry(batch, _from(f"198.51.100.{20 + i}"))
        assert r.status_code == 200 and r.json()["accepted"] == 20, r.text
