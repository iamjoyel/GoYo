"""The dashboard's 14-day daily-active trend (`active_by_day` on /api/admin/stats).

The dashboard sparkline and the analytics page's `dau_by_day` chart are built
by two separate pieces of code over the same table. If they ever diverge, one
of the two screens is lying about the same day, and nobody would notice from
the numbers alone -- so the agreement between them is asserted here directly.

Same database hazard as test_place_hours_api.py: other modules import `main`
bare, so a full-suite run must set GOYO_DATABASE_URL in the shell before
pytest starts. The guard below only protects a solo run of this file.
"""
import os
import sys
from datetime import datetime, timedelta

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_stats_trend.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

_ADMIN_EMAIL = "trend_admin@test.com"


def teardown_module(module):
    """Only ever removes the scratch path this file invented."""
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── Fixtures/helpers ─────────────────────────────────────────────────────────

def _ensure_admin() -> str:
    """Idempotently create the one admin user these tests authenticate as."""
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == _ADMIN_EMAIL).first():
            db.add(main.User(user_name="trend_admin", email=_ADMIN_EMAIL,
                             role="Admin", status="Active"))
            db.commit()
    finally:
        db.close()
    return _ADMIN_EMAIL


def _admin_headers():
    return {"Authorization": f"Bearer {main.create_session_token(_ensure_admin())}"}


def _login_event(email: str, days_ago: int):
    """Append one login event dated `days_ago` days back from now."""
    db = main.SessionLocal()
    try:
        ts = (datetime.now() - timedelta(days=days_ago)).isoformat()
        db.add(main.LoginEvent(user_email=email, device_name="Pixel",
                               created_at=ts))
        db.commit()
    finally:
        db.close()


def _stats():
    res = client.get("/api/admin/stats", headers=_admin_headers())
    assert res.status_code == 200, res.text
    return res.json()


# ── Tests ────────────────────────────────────────────────────────────────────

def test_active_by_day_is_a_full_fourteen_day_window():
    """Always 14 buckets, oldest first, ending today -- the sparkline assumes
    a fixed-width window and would misdraw a short or unordered one."""
    series = _stats()["active_by_day"]
    assert len(series) == 14
    dates = [p["date"] for p in series]
    assert dates == sorted(dates)
    assert dates[-1] == datetime.now().strftime("%Y-%m-%d")
    assert dates[0] == (datetime.now() - timedelta(days=13)).strftime("%Y-%m-%d")


def test_counts_distinct_users_not_raw_events():
    """Two sign-ins by one person on one day is one active user, not two.

    This is the whole reason the endpoint doesn't reuse `_series_by_day`,
    which counts timestamps.
    """
    _login_event("same_person@test.com", days_ago=3)
    _login_event("same_person@test.com", days_ago=3)
    _login_event("other_person@test.com", days_ago=3)

    target = (datetime.now() - timedelta(days=3)).strftime("%Y-%m-%d")
    series = {p["date"]: p["count"] for p in _stats()["active_by_day"]}
    assert series[target] == 2


def test_agrees_with_the_analytics_page_for_every_shared_day():
    """The dashboard and the analytics chart must never report different
    numbers for the same day."""
    _login_event("shared_a@test.com", days_ago=1)
    _login_event("shared_b@test.com", days_ago=1)
    _login_event("shared_a@test.com", days_ago=5)

    dash = {p["date"]: p["count"] for p in _stats()["active_by_day"]}
    res = client.get("/api/admin/analytics", headers=_admin_headers())
    assert res.status_code == 200, res.text
    analytics = {p["date"]: p["count"] for p in res.json()["dau_by_day"]}

    shared = set(dash) & set(analytics)
    assert shared, "the two windows should overlap"
    for day in shared:
        assert dash[day] == analytics[day], f"disagreement on {day}"


def test_events_outside_the_window_are_excluded():
    """An old sign-in must not leak into the 14-day window -- the SQL cutoff
    is what keeps this endpoint cheap enough to poll every 15 seconds."""
    _login_event("ancient@test.com", days_ago=40)
    series = _stats()["active_by_day"]
    assert len(series) == 14
    assert all(p["date"] >= (datetime.now() - timedelta(days=13)).strftime("%Y-%m-%d")
               for p in series)


def test_empty_window_reports_zeros_not_an_absent_series():
    """A quiet fortnight is still fourteen measured days. The sparkline draws
    a dimmed flat baseline from this; it must never receive an empty list and
    silently render nothing."""
    series = _stats()["active_by_day"]
    assert len(series) == 14
    assert all(isinstance(p["count"], int) and p["count"] >= 0 for p in series)
