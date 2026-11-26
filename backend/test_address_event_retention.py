"""Address events are kept only as long as a check reads them.

`address_events` records every address taken (sign-up, rename) and released
(rename), raw, with the account that did it. Nothing ever deleted a row, so
the table was an identifiable history of who held which address, kept
forever -- past the "limited period" the Privacy Policy gives security logs.

Every reader looks back minutes: the reuse fence (ADDRESS_REUSE_FENCE_S), a
sign-up ticket minted before a release (SIGNUP_TICKET_TTL_MIN), a write
whose session began before the address moved (_guard_address_writes), each
bounded by a cached session check (_TV_TTL_S). So the retention sweep deletes
a row ADDRESS_EVENT_RETENTION_DAYS after it was written, rows from before the
policy included, and these tests hold both halves: a recent event still
protects the address transition it records, and an expired one leaves no
address behind.
"""
import os
import sys
import time
import uuid

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_address_event_retention.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
import retention  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)
DAY = 86400.0
KEEP = retention.ADDRESS_EVENT_RETENTION_DAYS * DAY


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _quiet(monkeypatch):
    monkeypatch.setattr(main, "run_scheduled_maintenance",
                        lambda force=False: {})
    main.AccessGuardMiddleware._auth_hits.clear()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()


@pytest.fixture()
def db():
    session = main.SessionLocal()
    try:
        session.query(main.AddressEvent).delete()
        session.commit()
        yield session
    finally:
        session.rollback()
        session.close()


def _addr(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@events.test"


def _event(db, address, kind, age_s, user_id=None):
    db.add(main.AddressEvent(address=address, kind=kind, user_id=user_id,
                             at=time.time() - age_s))
    db.commit()


def _sweep(db):
    policy = next(p for p in retention.POLICIES if p.table == "address_events")
    return retention._expire_epoch(db, main.AddressEvent, policy)


def _events(db, address=None):
    db.expire_all()
    q = db.query(main.AddressEvent)
    if address is not None:
        q = q.filter(main.AddressEvent.address == address)
    return q.all()


# ── The policy itself ────────────────────────────────────────────────────────

def test_the_window_outlasts_every_check_and_stays_a_limited_period():
    """Longer than anything that reads an event, shorter than the 90 days
    sign-in history (the security log the policy names) is kept."""
    longest_need = max(main.ADDRESS_REUSE_FENCE_S, main._TV_TTL_S,
                       main.SIGNUP_TICKET_TTL_MIN * 60)
    assert KEEP > 24 * longest_need
    assert retention.ADDRESS_EVENT_RETENTION_DAYS < \
        retention.LOGIN_EVENT_RETENTION_DAYS
    policy = next(p for p in retention.POLICIES if p.table == "address_events")
    assert policy.age_epoch and policy.age_field == "at" and policy.why


def test_the_expiry_scan_has_its_index():
    names = {n for n, table, col in main._ADDITIVE_INDEXES
             if table == "address_events" and col == "at"}
    assert names == {"ix_address_events_at"}
    from sqlalchemy import inspect
    found = {i["name"] for i in inspect(main.engine).get_indexes("address_events")}
    assert "ix_address_events_at" in found


# ── Expired events leave nothing identifiable behind ─────────────────────────

def test_expired_events_go_and_recent_ones_stay(db):
    old_rename, old_signup = _addr("old-rename"), _addr("old-signup")
    recent = _addr("recent")
    # Rows from before the policy existed: nothing marks them, only their age.
    _event(db, old_rename, "released", KEEP + DAY, user_id=7)
    _event(db, old_signup, "acquired", KEEP + 60, user_id=8)
    _event(db, recent, "released", KEEP - 3600, user_id=9)
    _event(db, recent, "acquired", 10, user_id=10)

    assert _sweep(db) == 2

    assert _events(db, old_rename) == [] and _events(db, old_signup) == []
    assert sorted(e.kind for e in _events(db, recent)) == ["acquired", "released"]
    # Nothing anywhere still names the expired addresses or their accounts.
    left = _events(db)
    assert {e.address for e in left} == {recent}
    assert {e.user_id for e in left} == {9, 10}


def test_the_full_sweep_runs_the_policy_and_reports_it(db):
    a = _addr("report")
    _event(db, a, "released", KEEP + DAY)
    report = retention.run_retention(db)
    assert report["address_events"] == 1
    assert _events(db, a) == []


def test_an_undated_event_is_kept_not_guessed_at(db):
    a = _addr("undated")
    db.add(main.AddressEvent(address=a, kind="released", at=None))
    db.commit()
    assert _sweep(db) == 0
    assert len(_events(db, a)) == 1


def test_a_backlog_is_drained_in_bounded_batches(db, monkeypatch):
    monkeypatch.setattr(retention, "SWEEP_BATCH_SIZE", 2)
    for i in range(5):
        _event(db, _addr(f"backlog{i}"), "acquired", KEEP + DAY * (i + 1))
    keep = _addr("keep")
    _event(db, keep, "acquired", 60)
    assert [_sweep(db) for _ in range(4)] == [2, 2, 1, 0]
    assert [e.address for e in _events(db)] == [keep]


# ── Recent events still protect the transition they record ───────────────────

def test_a_recent_release_still_fences_the_address_after_a_sweep(db):
    a = _addr("fenced")
    _event(db, a, "released", 30)
    _sweep(db)
    assert "recently_released" in main._address_blockers(db, a)


def test_a_recent_release_still_refuses_an_older_signup_ticket(db, monkeypatch):
    """A ticket minted before the address changed hands is an earlier
    holder's: completing it must not sign in whoever holds the address now."""
    a = _addr("ticket")
    holder = main.User(user_name="u" + uuid.uuid4().hex[:12], email=a,
                       role="User", status="Active", joined="Nov 26, 2026")
    db.add(holder)
    db.commit()
    real_time = time.time
    monkeypatch.setattr(main.time, "time", lambda: real_time() - 600)
    ticket = main.create_signup_ticket(a, "email")      # ten minutes ago
    monkeypatch.setattr(main.time, "time", real_time)
    _event(db, a, "released", 300)                      # five minutes ago
    _sweep(db)

    r = client.post("/api/auth/signup/complete", json={
        "signup_ticket": ticket, "code": "000000", "first_name": "A",
        "last_name": "B", "dob": "1990-01-01", "gender": "other"})
    assert r.status_code == 401, r.text
    assert "session_token" not in r.text


def test_a_recent_release_still_refuses_a_write_under_the_left_address(db):
    a = _addr("left")
    _event(db, a, "released", 3600)
    _sweep(db)
    s = main.SessionLocal()
    try:
        s.add(main.ConnectNotification(user_email=a, type="match", payload="{}",
                                       created_at="2026-11-26T00:00:00"))
        with pytest.raises(main.HTTPException) as err:
            s.commit()
        assert err.value.status_code == 409
    finally:
        s.rollback()
        s.close()
