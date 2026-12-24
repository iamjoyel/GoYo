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


def test_what_only_counts_the_days_groups_and_invitations_goes_after_a_month(db):
    """The limits look one day back (social/groups.py). Beyond that, these rows
    say who made a group and when, long after the group itself was erased."""
    who = main.User(email="counted@example.com", status="Active")
    db.add(who)
    db.flush()
    for days in (0, 2, 29, 31, 400):
        db.add(main.ConnectGroupAction(
            user_id=who.id, kind="create", client_id=f"attempt-{days}",
            created_at=(datetime.now() - timedelta(days=days)).strftime(
                "%Y-%m-%d %H:%M:%S")))
    db.commit()
    assert run_retention(db)["connect_group_actions"] == 2
    assert sorted(a.client_id for a in db.query(main.ConnectGroupAction)) == [
        "attempt-0", "attempt-2", "attempt-29"]
    db.query(main.ConnectGroupAction).delete()
    db.delete(who)
    db.commit()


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


# --------------------------------------------------------------------------
# Secure Nearby & safety -- evidence goes when its case allows, not before
# --------------------------------------------------------------------------

def _future(days=0):
    return (datetime.now() + timedelta(days=days)).isoformat()


@pytest.fixture()
def safety_db(db):
    for model in (main.SafetyEvidence, main.SafetyReport, main.RiskSignal,
                  main.NearbyDeviceKey, main.NearbyKeyChallenge,
                  main.NearbyLinkConsent):
        db.query(model).delete()
    db.commit()
    return db


def _case(db, *, status="Open", resolved_days=None, purge=None):
    r = main.SafetyReport(client_report_id=f"c{datetime.now().timestamp()}",
                          source="nearby", reporter_email="r@example.com",
                          reason="spam", created_at=_iso(days=800),
                          captured_at=_iso(days=800), status=status,
                          resolved_at=(_iso(days=resolved_days)
                                       if resolved_days is not None else None))
    db.add(r)
    db.flush()
    db.add(main.SafetyEvidence(report_id=r.id, kind="message", wrapped="x",
                               created_at=_iso(days=800), purge_after=purge))
    db.commit()
    return r.id


def test_evidence_goes_once_its_purge_time_passes(safety_db):
    gone = _case(safety_db, status="Dismissed", resolved_days=100,
                 purge=_iso(days=10))
    kept = _case(safety_db, status="Actioned", resolved_days=100,
                 purge=_future(days=50))
    run_retention(safety_db)
    left = {e.report_id for e in safety_db.query(main.SafetyEvidence)}
    assert gone not in left and kept in left


def test_an_open_cases_evidence_is_never_swept(safety_db):
    open_case = _case(safety_db)       # no purge_after, however old
    run_retention(safety_db)
    assert safety_db.query(main.SafetyEvidence).filter(
        main.SafetyEvidence.report_id == open_case).count() == 1
    assert safety_db.query(main.SafetyReport).get(open_case) is not None


def test_closed_reports_go_after_two_years_with_their_evidence(safety_db):
    old = _case(safety_db, status="Dismissed", resolved_days=800,
                purge=_future(days=1))      # evidence still scheduled later
    recent = _case(safety_db, status="Dismissed", resolved_days=100,
                   purge=_future(days=1))
    run_retention(safety_db)
    assert safety_db.query(main.SafetyReport).get(old) is None
    assert safety_db.query(main.SafetyEvidence).filter(
        main.SafetyEvidence.report_id == old).count() == 0
    assert safety_db.query(main.SafetyReport).get(recent) is not None


def test_a_backlog_of_ageless_rows_does_not_hide_the_expired_ones(safety_db,
                                                                monkeypatch):
    """SQLite sorts NULL first. Without filtering them out of the batch, a
    batch-full of open cases would be read every sweep and the dated rows
    behind them would never be reached."""
    import retention
    monkeypatch.setattr(retention, "SWEEP_BATCH_SIZE", 3)
    for _ in range(5):
        _case(safety_db)                       # purge_after NULL
    due = _case(safety_db, status="Dismissed", resolved_days=100,
                purge=_iso(days=5))
    run_retention(safety_db)
    assert safety_db.query(main.SafetyEvidence).filter(
        main.SafetyEvidence.report_id == due).count() == 0


def test_a_retired_nearby_key_is_kept_a_year_and_an_active_one_forever(safety_db):
    safety_db.add(main.NearbyDeviceKey(user_email="k@example.com",
                                       ed_pub="aa" * 32, x_pub="bb" * 32,
                                       created_at=_iso(days=900),
                                       revoked_at=_iso(days=400)))
    safety_db.add(main.NearbyDeviceKey(user_email="k@example.com",
                                       ed_pub="cc" * 32, x_pub="dd" * 32,
                                       created_at=_iso(days=900),
                                       revoked_at=_iso(days=100)))
    safety_db.add(main.NearbyDeviceKey(user_email="k@example.com",
                                       ed_pub="ee" * 32, x_pub="ff" * 32,
                                       created_at=_iso(days=900)))
    safety_db.commit()
    run_retention(safety_db)
    assert sorted(k.ed_pub[:2] for k in
                  safety_db.query(main.NearbyDeviceKey)) == ["cc", "ee"]


def test_signals_challenges_and_consents_age_out(safety_db):
    safety_db.add(main.RiskSignal(kind="rate_limited", subject_key="aa" * 32,
                                  created_at=_iso(days=200)))
    safety_db.add(main.RiskSignal(kind="rate_limited", subject_key="aa" * 32,
                                  created_at=_iso(days=20)))
    safety_db.add(main.NearbyKeyChallenge(user_email="k@example.com",
                                          nonce="n1", created_at=_iso(days=2)))
    safety_db.add(main.NearbyLinkConsent(consent_id="c1", status="linked",
                                         expires_at=_iso(days=40),
                                         created_at=_iso(days=43)))
    safety_db.commit()
    run_retention(safety_db)
    assert safety_db.query(main.RiskSignal).count() == 1
    assert safety_db.query(main.NearbyKeyChallenge).count() == 0
    assert safety_db.query(main.NearbyLinkConsent).count() == 0


# --------------------------------------------------------------------------
# the batch -- spent only on rows that may actually go
# --------------------------------------------------------------------------

@pytest.fixture(autouse=True)
def _no_background_sweep(monkeypatch):
    """main starts its maintenance thread at import. Idle it, so it cannot run
    a sweep of its own against this database in the middle of a test."""
    monkeypatch.setattr(main, "run_scheduled_maintenance",
                        lambda force=False: {"skipped": True})


@pytest.fixture()
def plans_db(db):
    db.query(main.ItineraryItem).delete()
    db.query(main.GeneratedItinerary).delete()
    db.commit()
    return db


def _plan(db, created_at, *, saved=None, items=1):
    row = main.GeneratedItinerary(user_email="p@example.com",
                                  area_name="Edinburgh", num_days=1,
                                  saved_itinerary_id=saved,
                                  created_at=created_at)
    db.add(row)
    db.flush()
    for i in range(items):
        db.add(main.ItineraryItem(generated_itinerary_id=row.id, position=i,
                                  place_id=1))
    db.commit()
    return row.id


def _items(db, plan_id):
    return db.query(main.ItineraryItem).filter(
        main.ItineraryItem.generated_itinerary_id == plan_id).count()


def test_a_batch_of_older_saved_plans_does_not_hide_an_expired_unsaved_one(
        plans_db):
    """The sweep reads a bounded batch. Chosen before asking which plans may
    go, a batch's worth of older SAVED trips fills it on every run, and the
    expired unsaved plan behind them is never reached."""
    import retention
    plans_db.add_all([
        main.GeneratedItinerary(user_email="s@example.com",
                                saved_itinerary_id=i + 1,
                                created_at=_iso(days=400 + i % 300))
        for i in range(retention.SWEEP_BATCH_SIZE)])
    plans_db.commit()
    due = _plan(plans_db, _iso(days=30), items=2)

    report = run_retention(plans_db)

    assert plans_db.get(main.GeneratedItinerary, due) is None
    assert _items(plans_db, due) == 0
    assert report["generated_itineraries"] == 1
    # and every saved trip is still there, however old
    assert plans_db.query(main.GeneratedItinerary).filter(
        main.GeneratedItinerary.saved_itinerary_id.isnot(None)
    ).count() == retention.SWEEP_BATCH_SIZE


class _Noon(datetime):
    """A fixed clock, so a test can place rows either side of the cutoff on
    the same calendar day."""

    @classmethod
    def now(cls, tz=None):
        return cls(2026, 6, 15, 12, 0, 0)


def test_legacy_and_iso_stamps_are_compared_as_times_not_as_text(plans_db,
                                                                 monkeypatch):
    """Rows hold both "YYYY-MM-DD HH:MM:SS" (older writers) and ISO
    "YYYY-MM-DDTHH:MM:SS". As text a space sorts before "T", so on one day
    every legacy row comes first whatever its time. The cutoff here is
    2026-06-01 12:00: the legacy row is six hours inside the window and must
    stay, the ISO row is six hours past it and must go -- and must not wait
    behind the legacy one for a batch slot."""
    import retention
    monkeypatch.setattr(retention, "datetime", _Noon)
    monkeypatch.setattr(retention, "SWEEP_BATCH_SIZE", 1)
    kept = _plan(plans_db, "2026-06-01 18:00:00")
    due = _plan(plans_db, "2026-06-01T06:00:00")

    run_retention(plans_db)

    assert plans_db.get(main.GeneratedItinerary, due) is None
    assert plans_db.get(main.GeneratedItinerary, kept) is not None


def test_rows_with_a_blank_age_do_not_hide_the_expired_ones(db, monkeypatch):
    """An empty string is not NULL, and it sorts before every date. A batch
    of blank stamps -- which can never be aged, so never go -- must not stand
    in front of rows that can."""
    import retention
    monkeypatch.setattr(retention, "SWEEP_BATCH_SIZE", 3)
    for _ in range(5):
        db.add(main.LoginEvent(user_email="z@example.com", device_name="Blank",
                               created_at=""))
    db.add(main.LoginEvent(user_email="z@example.com", device_name="Old",
                           created_at=_iso(days=200)))
    db.commit()

    run_retention(db)

    names = [e.device_name for e in db.query(main.LoginEvent).all()]
    assert names == ["Blank"] * 5


def test_a_stamp_with_a_utc_offset_does_not_stop_the_sweep(db):
    """Compared as-is with the naive cutoff, an offset stamp raises, and the
    whole policy fails on every run from then on."""
    db.add(main.LoginEvent(user_email="u@example.com", device_name="Offset",
                           created_at=_iso(days=200) + "+00:00"))
    db.add(main.LoginEvent(user_email="u@example.com", device_name="Old",
                           created_at=_iso(days=200)))
    db.commit()

    report = run_retention(db)

    assert db.query(main.LoginEvent).count() == 0
    assert report["login_events"] == 2


def test_a_plan_saved_while_the_sweep_runs_is_kept(plans_db, monkeypatch):
    """The traveller saves the plan after the sweep chose it but before the
    sweep deletes it. The delete has to ask again, or it takes a saved trip."""
    import retention
    stamp = _iso(days=30)
    plan_id = _plan(plans_db, stamp, items=2)
    real_parse = retention._parse
    saved = []

    def parse_then_save(raw):
        if raw == stamp and not saved:
            saved.append(True)
            with main.SessionLocal() as other:   # the traveller's request
                other.query(main.GeneratedItinerary).filter(
                    main.GeneratedItinerary.id == plan_id
                ).update({"saved_itinerary_id": 777})
                other.commit()
        return real_parse(raw)

    monkeypatch.setattr(retention, "_parse", parse_then_save)

    run_retention(plans_db)

    assert saved, "the save never happened mid-sweep"
    plans_db.expire_all()
    assert plans_db.get(main.GeneratedItinerary, plan_id) is not None
    assert _items(plans_db, plan_id) == 2


def test_an_old_saved_plan_is_never_touched(plans_db):
    kept = _plan(plans_db, _iso(days=900), saved=42, items=3)
    run_retention(plans_db)
    assert plans_db.get(main.GeneratedItinerary, kept) is not None
    assert _items(plans_db, kept) == 3


@pytest.mark.skipif(not os.environ.get("GOYO_TEST_POSTGRES_URL"),
                    reason="needs a throwaway Postgres (GOYO_TEST_POSTGRES_URL)")
def test_the_sweep_query_runs_on_postgres_and_keeps_a_plan_saved_mid_sweep(
        monkeypatch):
    """Production is Postgres; the rest of this file runs on SQLite. The
    filter (LIKE, replace) and the row lock must be valid there too."""
    from sqlalchemy import create_engine
    from sqlalchemy.orm import sessionmaker
    import retention

    engine = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"])
    # The whole schema, not just the two tables: their foreign keys (users)
    # must exist first, as in the other Postgres tests.
    main.Base.metadata.create_all(engine)
    Session = sessionmaker(bind=engine)
    policy = next(p for p in POLICIES if p.table == "generated_itineraries")
    try:
        with Session() as db:
            db.query(main.ItineraryItem).delete()
            db.query(main.GeneratedItinerary).delete()
            db.commit()
            for i in range(20):
                _plan(db, _iso(days=400 + i), saved=i + 1)
            legacy_due = _plan(db, _stamp(days=60))
            race = _plan(db, _iso(days=30), items=2)
            recent = _plan(db, _iso(days=2))
            race_stamp = db.get(main.GeneratedItinerary, race).created_at
            real_parse = retention._parse

            def parse_then_save(raw):
                if raw == race_stamp:
                    with Session() as other:
                        other.query(main.GeneratedItinerary).filter(
                            main.GeneratedItinerary.id == race
                        ).update({"saved_itinerary_id": 777})
                        other.commit()
                return real_parse(raw)

            monkeypatch.setattr(retention, "_parse", parse_then_save)
            monkeypatch.setattr(retention, "SWEEP_BATCH_SIZE", 5)

            removed = retention._expire(db, main.GeneratedItinerary, policy)

            db.expire_all()
            assert removed == 1
            assert db.get(main.GeneratedItinerary, legacy_due) is None
            assert db.get(main.GeneratedItinerary, race) is not None
            assert _items(db, race) == 2
            assert db.get(main.GeneratedItinerary, recent) is not None
            assert db.query(main.GeneratedItinerary).filter(
                main.GeneratedItinerary.saved_itinerary_id.isnot(None)
            ).count() == 21
    finally:
        # Rows, not tables: the CI database is shared with other tests.
        with Session() as db:
            db.query(main.ItineraryItem).delete()
            db.query(main.GeneratedItinerary).delete()
            db.commit()
        engine.dispose()


# --------------------------------------------------------------------------
# unreadable stamps that LOOK like dates
# --------------------------------------------------------------------------
#
# "2001-02-30 ..." passes the SQL filter (date-shaped, older than the cutoff)
# and then fails the parse. They sort first, so a full batch of them used to
# be chosen by every sweep, kept, and chosen again -- and the expired rows
# behind them were never reached.

def _malformed(n, device="Malformed"):
    # Oldest of all, each its own unreadable day.
    return [main.LoginEvent(user_email="m@example.com", device_name=device,
                            created_at=f"2001-02-{30 + i % 2:02d} 99:{i:02d}:00")
            for i in range(n)]


def _review_rows(db):
    db.expire_all()
    return db.query(main.RetentionReviewRow).filter(
        main.RetentionReviewRow.table_name == "login_events").all()


@pytest.fixture()
def review_db(db):
    db.query(main.RetentionReviewRow).delete()
    db.commit()
    yield db
    db.query(main.RetentionReviewRow).delete()
    db.commit()


def test_a_full_batch_of_unreadable_stamps_does_not_hide_the_expired_rows(
        review_db, monkeypatch):
    import retention
    monkeypatch.setattr(retention, "SWEEP_BATCH_SIZE", 3)
    db = review_db
    db.add_all(_malformed(3))                       # exactly one full batch
    db.add_all(main.LoginEvent(user_email="m@example.com", device_name="Old",
                               created_at=_iso(days=200 + i)) for i in range(4))
    db.add(main.LoginEvent(user_email="m@example.com", device_name="Recent",
                           created_at=_iso(days=1)))
    db.commit()

    report = run_retention(db)

    names = sorted(e.device_name for e in db.query(main.LoginEvent).all())
    assert names == ["Malformed"] * 3 + ["Recent"]   # none deleted on a guess
    assert report["login_events"] == 4
    recorded = _review_rows(db)
    assert len(recorded) == 3
    assert all(r.raw_value.startswith("2001-02-") for r in recorded)


def test_more_unreadable_rows_than_one_sweep_reads_still_drain(review_db,
                                                              monkeypatch):
    """Two batches of two per sweep, five unreadable rows in front: the first
    sweep reads four of them and nothing it can delete. Recorded, they are
    not read again, so a later sweep -- bounded the same way -- gets there."""
    import retention
    monkeypatch.setattr(retention, "SWEEP_BATCH_SIZE", 2)
    monkeypatch.setattr(retention, "SWEEP_MAX_BATCHES", 2)
    db = review_db
    db.add_all(_malformed(5))
    db.add(main.LoginEvent(user_email="m@example.com", device_name="Old",
                           created_at=_iso(days=300)))
    db.commit()
    seen = []
    real_parse = retention._parse
    monkeypatch.setattr(retention, "_parse",
                        lambda raw: seen.append(raw) or real_parse(raw))

    assert run_retention(db)["login_events"] == 0
    assert len(seen) == 4 and len(_review_rows(db)) == 4

    seen.clear()
    assert run_retention(db)["login_events"] == 1
    # Only the fifth unreadable row and the expired one were read this time.
    assert len(seen) == 2
    names = sorted(e.device_name for e in db.query(main.LoginEvent).all())
    assert names == ["Malformed"] * 5
    assert len(_review_rows(db)) == 5

    seen.clear()
    assert run_retention(db)["login_events"] == 0
    assert seen == []                               # nothing re-read


def test_a_corrected_stamp_is_swept_and_its_review_entry_goes(review_db):
    db = review_db
    bad = _malformed(1)[0]
    db.add(bad)
    db.commit()
    run_retention(db)
    assert len(_review_rows(db)) == 1

    bad.created_at = _iso(days=400)                 # someone put it right
    db.commit()
    run_retention(db)

    assert db.query(main.LoginEvent).count() == 0
    assert _review_rows(db) == []


def test_readable_rows_not_yet_due_are_passed_not_met_again(review_db,
                                                            monkeypatch):
    """A stamp the SQL calls old and the parse calls not yet due (an offset
    that lands after the cutoff) is passed by the batch cursor, so a full
    batch of them cannot stand in front of rows that are due either."""
    import retention
    monkeypatch.setattr(retention, "SWEEP_BATCH_SIZE", 2)
    db = review_db
    db.add_all(main.LoginEvent(user_email="m@example.com", device_name="Early",
                               created_at=f"2001-01-0{i + 1} 00:00:00")
               for i in range(2))
    db.add(main.LoginEvent(user_email="m@example.com", device_name="Old",
                           created_at=_iso(days=300)))
    db.commit()
    real_parse = retention._parse
    # The two earliest parse as "now": readable, and not due.
    monkeypatch.setattr(
        retention, "_parse",
        lambda raw: datetime.now() if raw.startswith("2001-01-0")
        else real_parse(raw))

    assert run_retention(db)["login_events"] == 1
    names = sorted(e.device_name for e in db.query(main.LoginEvent).all())
    assert names == ["Early", "Early"]
    assert _review_rows(db) == []                   # readable: not for review
