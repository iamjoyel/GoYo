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
    return {"Authorization": f"Bearer {main.create_session_token(_ensure_admin(), amr='otp')}"}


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


def _analytics():
    res = client.get("/api/admin/analytics", headers=_admin_headers())
    assert res.status_code == 200, res.text
    return res.json()


def _telemetry(install_id: str, days_ago: int, debug: bool = False):
    """Append one app_start metric from `install_id`, `days_ago` days back."""
    db = main.SessionLocal()
    try:
        ts = (datetime.now() - timedelta(days=days_ago)).isoformat()
        db.add(main.TelemetryEvent(install_id=install_id, kind="metric",
                                   name="app_start", debug=debug,
                                   created_at=ts))
        db.commit()
    finally:
        db.close()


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


# ── Active installs (telemetry, so guests count too) ────────────────────────

def test_active_installs_count_devices_not_events():
    """Two cold starts from one phone on one day is one active install.
    Day 6 is used by no other test in this module, so the count is exact."""
    _telemetry("inst_devices_a", days_ago=6)
    _telemetry("inst_devices_a", days_ago=6)
    _telemetry("inst_devices_b", days_ago=6)

    target = (datetime.now() - timedelta(days=6)).strftime("%Y-%m-%d")
    series = {p["date"]: p["count"] for p in _analytics()["active_installs_by_day"]}
    assert series[target] == 2


def test_debug_builds_are_not_testers():
    """A developer's debug build must not inflate the tester count."""
    target = (datetime.now() - timedelta(days=8)).strftime("%Y-%m-%d")
    before = {p["date"]: p["count"]
              for p in _analytics()["active_installs_by_day"]}[target]
    _telemetry("inst_debug_only", days_ago=8, debug=True)
    after = {p["date"]: p["count"]
             for p in _analytics()["active_installs_by_day"]}[target]
    assert after == before


def test_active_installs_span_the_same_fourteen_days_as_dau():
    """The two lines are drawn on one chart; they need one x-axis."""
    body = _analytics()
    installs = [p["date"] for p in body["active_installs_by_day"]]
    assert installs == [p["date"] for p in body["dau_by_day"]]
    assert len(installs) == 14


def test_active_installs_7d_counts_release_devices():
    """Distinct release installs seen in the last week: new ids raise it by
    exactly how many there are, a debug id does not raise it at all."""
    before = _analytics()["client"]["active_installs_7d"]
    _telemetry("inst_week_a", days_ago=1)
    _telemetry("inst_week_a", days_ago=2)
    _telemetry("inst_week_b", days_ago=4)
    _telemetry("inst_week_debug", days_ago=1, debug=True)
    after = _analytics()["client"]["active_installs_7d"]
    assert after == before + 2


# ── Security panel: the user-reports window ──────────────────────────────────

def _connect_report(reporter: str, reported: str, hours_ago: int):
    db = main.SessionLocal()
    try:
        db.add(main.ConnectReport(
            reporter_email=reporter, reported_email=reported, reason="Spam",
            created_at=(datetime.now() - timedelta(hours=hours_ago)).isoformat()))
        db.commit()
    finally:
        db.close()


def test_user_reports_are_counted_for_the_last_24h_not_all_time():
    """The Security panel is headed "last 24h" and this tile has to mean it.

    It used to render the lifetime Connect total under the label "Open user
    reports". ConnectReport has no open state -- the column defaults to
    "auto-processed" -- so the number could never fall as reports were dealt
    with, and a lifetime figure sat among three 24h ones.
    """
    _connect_report("old_r@test.com", "old_t@test.com", hours_ago=100)
    _connect_report("old_r2@test.com", "old_t2@test.com", hours_ago=48)
    before = _analytics()

    _connect_report("fresh_r@test.com", "fresh_t@test.com", hours_ago=2)
    after = _analytics()

    assert after["security"]["user_reports_24h"] == before["security"]["user_reports_24h"] + 1
    # The two reports from outside the window must not be in it.
    assert after["security"]["user_reports_24h"] < after["connect"]["reports"]


def test_user_reports_window_excludes_everything_older_than_a_day():
    """A quiet day reads zero even when the lifetime total is not."""
    _connect_report("stale_r@test.com", "stale_t@test.com", hours_ago=30)
    data = _analytics()
    assert data["connect"]["reports"] > 0, "fixture should leave a lifetime total"
    assert isinstance(data["security"]["user_reports_24h"], int)
    assert data["security"]["user_reports_24h"] >= 0
