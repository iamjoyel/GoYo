"""Retention: what the database is allowed to keep, and for how long.

Auto-deleting old rows is the cheapest way to keep Supabase usage flat, but a
retention sweep is irreversible -- so every policy here is asserted twice:
that it deletes what it should, AND that it leaves the neighbouring rows
alone. A sweep that quietly took a year of someone's device history with it
would be far worse than the disk it saved.

The rule the policies follow: aggregates and user-owned data persist,
everything transient expires.
"""
import os
from datetime import datetime, timedelta

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_retention.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest

import main
from retention import POLICIES, run_retention


def _iso(days=0, hours=0):
    return (datetime.now() - timedelta(days=days, hours=hours)).isoformat()


@pytest.fixture()
def db():
    session = main.SessionLocal()
    try:
        # Start from a known-empty state for the tables under test.
        session.query(main.LoginEvent).delete()
        session.query(main.LoginCode).delete()
        session.query(main.TelemetryEvent).delete()
        session.query(main.AuditLog).delete()
        session.query(main.AppFeedback).delete()
        session.query(main.PushDevice).delete()
        session.commit()
        yield session
    finally:
        session.close()


# --------------------------------------------------------------------------
# the policy table itself
# --------------------------------------------------------------------------

def test_every_policy_explains_itself():
    """A retention policy deletes user data forever. Anyone reading this list
    should be able to see what goes, when, and why -- without opening the
    implementation."""
    assert POLICIES, "there must be at least one policy"
    for policy in POLICIES:
        assert policy.name
        assert policy.why, f"{policy.name} does not say why"
        assert policy.max_age_hours > 0, f"{policy.name} has no age limit"


def test_no_policy_touches_data_a_traveller_owns():
    """Saved trips, saved places, ratings, visits and photos are the
    traveller's own -- deleting them to save disk would be taking something
    that was given to us, not clearing up after ourselves."""
    owned = {
        "saved_itineraries", "saved_places", "place_ratings", "place_visits",
        "visit_photos", "users", "places", "connect_messages",
    }
    for policy in POLICIES:
        assert policy.table not in owned, (
            f"{policy.name} would expire {policy.table}, which belongs to the user")


# --------------------------------------------------------------------------
# login codes -- dead the moment they expire
# --------------------------------------------------------------------------

def test_a_long_expired_login_code_is_swept(db):
    db.add(main.LoginCode(email="a@example.com", code_hash="x",
                          expires_at=_iso(days=2), created_at=_iso(days=2)))
    db.commit()

    run_retention(db)

    assert db.query(main.LoginCode).count() == 0


def test_a_code_that_only_just_expired_is_kept_for_support(db):
    """"I never got my code" is asked hours later, not days."""
    db.add(main.LoginCode(email="b@example.com", code_hash="x",
                          expires_at=_iso(hours=2), created_at=_iso(hours=2)))
    db.commit()

    run_retention(db)

    assert db.query(main.LoginCode).count() == 1


def test_a_live_code_is_never_swept(db):
    """Sweeping an unexpired code would sign somebody out mid-login."""
    future = (datetime.now() + timedelta(minutes=10)).isoformat()
    db.add(main.LoginCode(email="c@example.com", code_hash="x",
                          expires_at=future, created_at=_iso()))
    db.commit()

    run_retention(db)

    assert db.query(main.LoginCode).count() == 1


# --------------------------------------------------------------------------
# device history -- a security surface, kept longer than ordinary logs
# --------------------------------------------------------------------------

def test_ancient_device_history_is_swept_but_recent_history_survives(db):
    db.add(main.LoginEvent(user_email="d@example.com", device_name="Old",
                           created_at=_iso(days=200)))
    db.add(main.LoginEvent(user_email="d@example.com", device_name="Recent",
                           created_at=_iso(days=10)))
    db.commit()

    run_retention(db)

    remaining = [e.device_name for e in db.query(main.LoginEvent).all()]
    assert remaining == ["Recent"]


def test_device_history_outlives_the_ordinary_log_retention(db):
    """Deliberately not 30 days: "where has my account been signed in" is a
    security question, and a month is a short memory for it."""
    db.add(main.LoginEvent(user_email="e@example.com", device_name="TwoMonths",
                           created_at=_iso(days=60)))
    db.commit()

    run_retention(db)

    assert db.query(main.LoginEvent).count() == 1


# --------------------------------------------------------------------------
# diagnostics
# --------------------------------------------------------------------------

def test_telemetry_older_than_a_month_goes(db):
    db.add(main.TelemetryEvent(kind="crash", created_at=_iso(days=45)))
    db.add(main.TelemetryEvent(kind="crash", created_at=_iso(days=5)))
    db.commit()

    run_retention(db)

    assert db.query(main.TelemetryEvent).count() == 1


def test_feedback_older_than_a_year_goes(db):
    """Triage records: a year covers any release history anyone will ask
    about, and last month's report must still be there to mark fixed."""
    db.add(main.AppFeedback(kind="bug", text="x", created_at=_iso(days=400)))
    db.add(main.AppFeedback(kind="bug", text="x", created_at=_iso(days=30)))
    db.commit()

    run_retention(db)

    assert db.query(main.AppFeedback).count() == 1


# --------------------------------------------------------------------------
# phones -- a push registration is an address, and a dead install's goes
# --------------------------------------------------------------------------

def _stamp(days=0):
    """The "YYYY-MM-DD HH:MM:SS" form _now_str() writes, which is what
    push_devices.last_seen_at actually holds -- not _iso()'s."""
    return (datetime.now() - timedelta(days=days)).strftime("%Y-%m-%d %H:%M:%S")


def test_a_phone_unseen_for_two_months_is_forgotten(db):
    """last_seen_at moves whenever the app registers (at most once a day
    since app 1.0.0+41), and an uninstalled app never says
    goodbye -- so a phone silent for three months is gone, and one used last
    week is still someone's phone. Both were registered long ago, so the
    sweep has to be reading last_seen_at, not created_at."""
    db.add(main.PushDevice(user_email="h@example.com", token="gone-phone",
                           platform="android", created_at=_iso(days=400),
                           last_seen_at=_stamp(days=90)))
    db.add(main.PushDevice(user_email="h@example.com", token="live-phone",
                           platform="android", created_at=_iso(days=400),
                           last_seen_at=_stamp(days=5)))
    db.commit()

    report = run_retention(db)

    assert [d.token for d in db.query(main.PushDevice).all()] == ["live-phone"]
    assert report["push_devices"] == 1


# --------------------------------------------------------------------------
# robustness -- a sweep must never be the thing that takes the API down
# --------------------------------------------------------------------------

def test_a_row_with_an_unreadable_timestamp_is_left_alone_not_guessed_at(db):
    """Better a stray row forever than deleting one whose age we cannot
    actually establish."""
    db.add(main.LoginEvent(user_email="f@example.com", device_name="Broken",
                           created_at="not-a-timestamp"))
    db.commit()

    run_retention(db)

    assert db.query(main.LoginEvent).count() == 1


def test_the_sweep_reports_what_it_removed(db):
    db.add(main.TelemetryEvent(kind="crash", created_at=_iso(days=99)))
    db.add(main.LoginEvent(user_email="g@example.com", device_name="Old",
                           created_at=_iso(days=400)))
    db.commit()

    report = run_retention(db)

    assert report["telemetry_events"] == 1
    assert report["login_events"] == 1


def test_a_sweep_over_an_empty_database_is_a_no_op_not_an_error(db):
    assert all(count == 0 for count in run_retention(db).values())
