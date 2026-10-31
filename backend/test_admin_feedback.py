"""The admin feedback triage platform: schema, query layer and workflow.

The seven triage columns, the six indexes the triage filters sit on, the
`feedback_events` history table, and then `GET /api/admin/feedback` and its
detail endpoint -- filtering, sorting, paging and the facets the filter bar is
built from. Finally the triage workflow itself: the PATCH and its event trail,
the SLA stamps, bulk edits, the assignee list, the priority suggestion and the
CSV export.

A fresh test database proves almost nothing here, for the reason
test_schema_migrations.py exists: `create_all()` creates missing TABLES but
never missing COLUMNS, and `index=True` is only acted on when create_all is the
thing that creates the table. `app_feedback` shipped long before any of this,
so the only arrangement that resembles a deploy is an OLD database meeting NEW
code -- which the additive tests below build by hand on their own file and then
run main.py's own migration function against.

Same database hazard as test_admin_stats_trend.py: other modules import `main`
bare, so a full-suite run must set GOYO_DATABASE_URL in the shell before pytest
starts. The guard below only protects a solo run of this file.
"""
import csv
import io
import os
import sys
import uuid
from datetime import datetime

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_feedback.db")
# A second file, built to look like a database from before triage existed.
_OLD_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                       "_test_admin_feedback_old.db")
for _path in (_SCRATCH_DB, _OLD_DB):
    for _suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_path + _suffix)
        except (FileNotFoundError, PermissionError):
            pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pytest  # noqa: E402
from sqlalchemy import create_engine, inspect, text  # noqa: E402

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

# The columns task 1 added, and the indexes task 3 added, named explicitly:
# deriving them from the model would make this test agree with any mistake the
# model makes.
_TRIAGE_COLUMNS = ("priority", "severity", "assignee_email", "resolution",
                   "first_response_at", "resolved_at", "updated_at")
_TRIAGE_INDEXES = ("ix_app_feedback_platform", "ix_app_feedback_device_model",
                   "ix_app_feedback_screen", "ix_app_feedback_priority",
                   "ix_app_feedback_severity", "ix_app_feedback_assignee_email")

# app_feedback as it was before triage: what a production database still looks
# like at the moment this code is deployed onto it.
_PRE_TRIAGE_APP_FEEDBACK = """
CREATE TABLE app_feedback (
    id INTEGER NOT NULL PRIMARY KEY,
    install_id VARCHAR,
    user_email VARCHAR,
    kind VARCHAR,
    text VARCHAR,
    screen VARCHAR,
    app_version VARCHAR,
    platform VARCHAR,
    os_version VARCHAR,
    device_model VARCHAR,
    created_at VARCHAR,
    status VARCHAR,
    fixed_in VARCHAR,
    admin_note VARCHAR
)
"""


def teardown_module(module):
    """Only ever removes the two scratch paths this file invented."""
    main.engine.dispose()
    for path in (_SCRATCH_DB, _OLD_DB):
        for suffix in ("", "-wal", "-shm"):
            try:
                os.remove(path + suffix)
            except (FileNotFoundError, PermissionError):
                pass


# ── Helpers ──────────────────────────────────────────────────────────────────

def _columns(engine, table):
    return {c["name"] for c in inspect(engine).get_columns(table)}


def _indexes(engine, table):
    return {i["name"] for i in inspect(engine).get_indexes(table)}


def _old_database():
    """A fresh engine over a database holding only the pre-triage table."""
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_OLD_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass
    engine = create_engine(f"sqlite:///{_OLD_DB}",
                           connect_args={"check_same_thread": False})
    with engine.connect() as conn:
        conn.execute(text(_PRE_TRIAGE_APP_FEEDBACK))
        conn.commit()
    return engine


def _migrate(engine):
    """main.py's own startup migration, run against `engine`.

    The function itself, not a reimplementation of it: a local copy driven off
    `main._ADDITIVE_COLUMNS` can only ever prove the two lists are spelt right,
    which is how the entire column loop could be commented out with every test
    here still green.

    This old database holds app_feedback alone, so the `users` and `places`
    entries find no table, print and are swallowed -- the print-and-continue
    path doing exactly its job, not the test looking the other way.
    """
    with engine.connect() as conn:
        main._run_additive_migrations(conn, is_sqlite=True)


# ── The live database, after startup ────────────────────────────────────────

def test_all_seven_triage_columns_exist_after_startup():
    actual = _columns(main.engine, "app_feedback")
    missing = set(_TRIAGE_COLUMNS) - actual
    assert not missing, (
        f"app_feedback is missing {sorted(missing)} -- every triage query would "
        f"500, which on Postgres means a 502 for the whole API")


def test_the_six_triage_indexes_exist_after_startup():
    actual = _indexes(main.engine, "app_feedback")
    missing = set(_TRIAGE_INDEXES) - actual
    assert not missing, (
        f"app_feedback is missing {sorted(missing)} -- the admin filters would "
        f"work, slowly, with nothing to tell anyone they are scanning the table")


def test_the_feedback_events_table_exists_after_startup():
    assert "feedback_events" in inspect(main.engine).get_table_names()
    declared = {c.name for c in main.FeedbackEvent.__table__.columns}
    actual = _columns(main.engine, "feedback_events")
    assert not declared - actual, (
        f"feedback_events is missing {sorted(declared - actual)}")


# ── The registrations the migration depends on ──────────────────────────────

def test_every_triage_column_is_registered_in_the_additive_list():
    """A column on the model but not in _ADDITIVE_COLUMNS deploys clean and
    then 502s on the first query. Named explicitly so forgetting one fails
    here and not in production."""
    registered = {(t, c) for t, c, _s, _p in main._ADDITIVE_COLUMNS}
    for column in _TRIAGE_COLUMNS:
        assert ("app_feedback", column) in registered, (
            f"app_feedback.{column} was added to a table that already existed "
            f"and is not in _ADDITIVE_COLUMNS -- Postgres would never get it")


def test_feedback_events_is_not_in_the_additive_list():
    """It is a brand-new TABLE, which create_all does create. An additive
    column entry for it would ALTER a table that may not exist yet."""
    tables = {t for t, _c, _s, _p in main._ADDITIVE_COLUMNS}
    assert "feedback_events" not in tables


# ── An old database meeting new code (the deploy) ───────────────────────────

def test_an_older_app_feedback_gains_the_triage_columns():
    """The check the pref_interests outage needed, for these columns: start
    from a table that predates them and confirm the migration adds them."""
    engine = _old_database()
    try:
        before = _columns(engine, "app_feedback")
        assert not before & set(_TRIAGE_COLUMNS), (
            "the fixture is supposed to predate triage")

        _migrate(engine)

        after = _columns(engine, "app_feedback")
        missing = set(_TRIAGE_COLUMNS) - after
        assert not missing, (
            f"the additive migration did not add {sorted(missing)} to an "
            f"existing app_feedback")
    finally:
        engine.dispose()


def test_an_older_app_feedback_gains_the_triage_indexes():
    """`index=True` does nothing here -- create_all is not creating this table.
    Only the explicit CREATE INDEX block can produce these."""
    engine = _old_database()
    try:
        assert not _indexes(engine, "app_feedback") & set(_TRIAGE_INDEXES)

        _migrate(engine)

        missing = set(_TRIAGE_INDEXES) - _indexes(engine, "app_feedback")
        assert not missing, (
            f"the additive index migration did not create {sorted(missing)}")
    finally:
        engine.dispose()


def test_a_second_startup_over_a_migrated_database_is_a_no_op():
    """Every container restart runs this block again, and a rolling deploy runs
    two copies of it at once. Re-running must neither fail nor duplicate."""
    engine = _old_database()
    try:
        _migrate(engine)
        columns_once = _columns(engine, "app_feedback")
        indexes_once = _indexes(engine, "app_feedback")

        _migrate(engine)   # must not raise

        assert _columns(engine, "app_feedback") == columns_once
        assert _indexes(engine, "app_feedback") == indexes_once
    finally:
        engine.dispose()


def test_the_columns_are_migrated_before_the_indexes():
    """Three of the six indexes are on columns the same run is still adding.

    Move the index loop above the column loop and `CREATE INDEX ON
    app_feedback(priority)` hits a table without that column: it raises, gets
    printed, is swallowed, and the API boots with three of its filters
    unindexed -- staying that way until something restarts the process, which
    on a box that is deployed and then left alone can be weeks. Nothing else
    here would notice: the live-engine test above runs against a table
    create_all made with all seven columns, so there the order cannot matter.
    """
    engine = _old_database()
    try:
        _migrate(engine)

        on_new_columns = {"ix_app_feedback_priority",
                          "ix_app_feedback_severity",
                          "ix_app_feedback_assignee_email"}
        assert on_new_columns <= set(_TRIAGE_INDEXES), \
            "these are meant to be three of the six, named the same way"
        missing = on_new_columns - _indexes(engine, "app_feedback")
        assert not missing, (
            f"{sorted(missing)} were not created -- the index migration ran "
            f"before the columns it indexes existed")
    finally:
        engine.dispose()


@pytest.mark.skipif(not os.getenv("GOYO_TEST_POSTGRES_URL"),
                    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")
def test_an_older_app_feedback_is_migrated_on_real_postgres():
    """The same deploy again, on the backend production actually runs.

    Every other migration test here is SQLite, so the other half of
    _run_additive_migrations -- `ADD COLUMN IF NOT EXISTS`, and the Postgres
    types, which are not always the SQLite ones -- has until now first run on
    the production database. A type Postgres rejects deploys green, prints a
    warning into a log nobody reads, boots, and 502s on the first triage query.

    In a schema of its own, because the shared CI database already holds a
    modern app_feedback from another module's create_all(). `search_path` names
    only that schema, so `app_feedback` can only mean this throwaway copy, and
    the `users` and `places` entries find no table at all -- they print and are
    swallowed, and cannot reach the real tables in `public`.
    """
    engine = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"])
    schema = f"goyo_old_feedback_{uuid.uuid4().hex[:8]}"
    try:
        with engine.connect() as conn:
            conn.execute(text(f"CREATE SCHEMA {schema}"))
            conn.execute(text(f"SET search_path TO {schema}"))
            conn.execute(text(_PRE_TRIAGE_APP_FEEDBACK))
            # Committed before the migration runs, so the search_path survives
            # the rollbacks the swallowed `users`/`places` failures trigger --
            # an uncommitted SET would be undone by the first one.
            conn.commit()

            def columns():
                return {c["name"] for c in inspect(engine).get_columns(
                    "app_feedback", schema=schema)}

            def indexes():
                return {i["name"] for i in inspect(engine).get_indexes(
                    "app_feedback", schema=schema)}

            assert not columns() & set(_TRIAGE_COLUMNS), \
                "the fixture is supposed to predate triage"

            main._run_additive_migrations(conn, is_sqlite=False)

            # The rollbacks after the swallowed `users`/`places` failures must
            # not have taken the search_path with them: if they had, every
            # ALTER after the first failure went to public.app_feedback and
            # this test would be migrating the shared table, not the fixture.
            assert conn.execute(text("SHOW search_path")).scalar() == schema

            missing_columns = set(_TRIAGE_COLUMNS) - columns()
            assert not missing_columns, (
                f"Postgres did not get {sorted(missing_columns)} -- every "
                f"triage query would 500, so the whole API 502s")
            missing_indexes = set(_TRIAGE_INDEXES) - indexes()
            assert not missing_indexes, (
                f"Postgres did not get {sorted(missing_indexes)}")
    finally:
        with engine.connect() as conn:
            conn.execute(text(f"DROP SCHEMA IF EXISTS {schema} CASCADE"))
            conn.commit()
        engine.dispose()


# ── The query layer: fixtures ───────────────────────────────────────────────
#
# Every list assertion below asks for `q=_MARK`, so the set under test is
# exactly the cohort these fixtures insert -- however much other feedback a
# full-suite run has already left in the shared scratch database. That does
# make `q` load-bearing for the rest of the file, which is why it is the first
# thing asserted.

_ADMIN_EMAIL = "feedback_platform_admin@test.com"
_ASSIGNEE_A = "zqx_assignee_a@test.com"
_ASSIGNEE_B = "zqx_assignee_b@test.com"

_MARK = "ZqxMarker"            # in the `text` of every cohort row
_SCREEN_MARK = "ZqxScreenOnly"  # in the `screen` of one row whose text is clean

# Newest first, which is what an unsorted request must return.
_NEWEST_FIRST = ["zeta", "epsilon", "delta", "gamma", "beta", "alpha"]

_COHORT: dict = {}        # label -> feedback id
_LABEL_BY_ID: dict = {}


def _headers():
    """Bearer token of an Active Admin, which is what AccessGuard wants."""
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(
                main.User.email == _ADMIN_EMAIL).first():
            db.add(main.User(user_name="fbplatform", email=_ADMIN_EMAIL,
                             role="Admin", status="Active"))
            db.commit()
    finally:
        db.close()
    return {"Authorization": f"Bearer {main.create_session_token(_ADMIN_EMAIL, amr='otp')}"}


def _feedback(**over) -> int:
    """One feedback row, inserted straight into the database.

    Direct insert rather than POST /api/app/feedback: these fixtures need to
    choose `created_at` and the triage columns, and the submit endpoint
    deliberately accepts neither.
    """
    fields = {
        "install_id": "zqx-install-1", "user_email": None, "kind": "bug",
        "text": f"{_MARK} row", "screen": "ZqxHome", "app_version": "9.9.1",
        "platform": "zqxdroid", "os_version": "14", "device_model": "Zqx Pixel",
        "created_at": "2026-01-01T00:00:00", "status": "New",
    }
    fields.update(over)
    db = main.SessionLocal()
    try:
        row = main.AppFeedback(**fields)
        db.add(row)
        db.commit()
        db.refresh(row)
        return row.id
    finally:
        db.close()


def _cohort() -> dict:
    """Six marked rows spanning every filterable column, built once.

    Deliberately not one-dimensional: each row differs from its neighbours in
    several columns at once, so a filter that quietly matches on the wrong
    column cannot still return the right set.
    """
    if _COHORT:
        return _COHORT
    spec = [
        ("alpha",   dict(created_at="2026-01-01T00:00:00", status="New",
                         kind="bug", priority="Urgent", severity="Critical",
                         platform="zqxdroid", app_version="9.9.1",
                         device_model="Zqx Pixel", screen="ZqxHome",
                         assignee_email=_ASSIGNEE_A,
                         install_id="zqx-install-1")),
        ("beta",    dict(created_at="2026-02-01T00:00:00", status="Planned",
                         kind="idea", priority="Low", severity="Cosmetic",
                         platform="zqxos", app_version="9.9.2",
                         device_model="Zqx Phone", screen="ZqxPlanner",
                         assignee_email=None,
                         install_id="zqx-install-1")),
        ("gamma",   dict(created_at="2026-03-01T00:00:00", status="Fixed",
                         kind="praise", priority="Normal", severity="Minor",
                         platform="zqxdroid", app_version="9.9.1",
                         device_model="Zqx Tab", screen="ZqxProfile",
                         assignee_email=_ASSIGNEE_B,
                         install_id="zqx-install-2")),
        ("delta",   dict(created_at="2026-04-01T00:00:00", status="Won't fix",
                         kind="bug", priority="High", severity="Major",
                         platform="zqxos", app_version="9.9.3",
                         device_model="Zqx Phone", screen="ZqxHome",
                         assignee_email=_ASSIGNEE_A,
                         install_id="zqx-install-2")),
        # Nothing triaged yet: the row that proves an unset priority is not a
        # zero and does not vanish from an unfiltered list.
        ("epsilon", dict(created_at="2026-05-01T00:00:00", status="New",
                         kind="other", priority=None, severity=None,
                         platform="zqxdroid", app_version="9.9.2",
                         device_model="Zqx Pixel", screen="ZqxPlanner",
                         assignee_email=None,
                         install_id="zqx-install-3")),
        ("zeta",    dict(created_at="2026-06-01T00:00:00", status="New",
                         kind="bug", priority="Urgent", severity="Critical",
                         platform="zqxos", app_version="9.9.1",
                         device_model="Zqx Tab", screen="ZqxHome",
                         assignee_email=_ASSIGNEE_B,
                         install_id="zqx-install-3")),
    ]
    for label, over in spec:
        _COHORT[label] = _feedback(text=f"{_MARK} {label}", **over)
    # The marker in `screen` only, so "q searches both" cannot be faked by
    # searching `text` alone.
    _COHORT["screenonly"] = _feedback(
        text="a plain body with no marker in it at all", screen=_SCREEN_MARK,
        created_at="2026-07-01T00:00:00", install_id="zqx-install-screen")
    _LABEL_BY_ID.update({v: k for k, v in _COHORT.items()})
    return _COHORT


def _list(**params) -> dict:
    res = client.get("/api/admin/feedback", params=params, headers=_headers())
    assert res.status_code == 200, res.text
    return res.json()


def _marked(**params) -> dict:
    """The list endpoint, narrowed to the cohort."""
    _cohort()
    params.setdefault("q", _MARK)
    return _list(**params)


def _labels(body: dict) -> list:
    """Cohort labels of the returned items, in the order they came back."""
    return [_LABEL_BY_ID.get(i["id"], f"<foreign:{i['id']}>")
            for i in body["items"]]


def _detail(feedback_id: int):
    return client.get(f"/api/admin/feedback/{feedback_id}", headers=_headers())


# ── The row shape ───────────────────────────────────────────────────────────

def test_a_list_item_carries_the_triage_fields_and_never_an_address():
    ids = _cohort()
    body = _marked(q=f"{_MARK} alpha")
    item = next(i for i in body["items"] if i["id"] == ids["alpha"])
    assert item["priority"] == "Urgent"
    assert item["severity"] == "Critical"
    assert item["assignee_email"] == _ASSIGNEE_A
    assert item["install_id"] == "zqx-install-1"
    for field in ("resolution", "first_response_at", "resolved_at",
                  "updated_at"):
        assert field in item, f"{field} is missing from the row"
        # Nobody has actioned this row: unmeasured, which is not zero.
        assert item[field] is None, f"{field} invented a value"
    assert "user_email" not in item, \
        "the dashboard has no business holding a tester's address"
    assert item["from_account"] is False


# ── Paging ──────────────────────────────────────────────────────────────────

def test_an_unsorted_page_is_newest_first_and_says_where_it_is():
    body = _marked()
    assert _labels(body) == _NEWEST_FIRST
    assert body["total"] == 6
    assert body["page"] == 1
    assert body["page_size"] >= 1


def test_page_and_page_size_walk_the_filtered_set():
    pages = [_marked(page=n, page_size=2) for n in (1, 2, 3)]
    assert [_labels(p) for p in pages] == [
        ["zeta", "epsilon"], ["delta", "gamma"], ["beta", "alpha"]]
    # `total` is the size of the match, not of the page -- it is what the
    # "1-2 of 6" line and the page count are both computed from.
    assert [p["total"] for p in pages] == [6, 6, 6]
    assert [p["page"] for p in pages] == [1, 2, 3]
    assert [p["page_size"] for p in pages] == [2, 2, 2]
    seen = [i["id"] for p in pages for i in p["items"]]
    assert len(seen) == len(set(seen)), "a row appeared on two pages"


def test_a_page_past_the_end_is_empty_rather_than_an_error():
    body = _marked(page=99, page_size=2)
    assert body["items"] == []
    assert body["total"] == 6


def test_page_size_is_clamped_and_page_cannot_go_below_one():
    """The 500-row cap is gone; what replaces it must not let a caller ask for
    the whole table in one request."""
    huge = _list(page_size=500)
    assert huge["page_size"] <= 100, "page_size must be clamped to 100"
    assert len(huge["items"]) <= 100

    for asked in (0, -5):
        small = _marked(page_size=asked)
        assert small["page_size"] >= 1, "page_size must clamp up to 1"
        assert small["items"], "a clamped page_size still returns rows"

    for asked in (0, -3):
        assert _marked(page=asked)["page"] == 1


# ── Search ──────────────────────────────────────────────────────────────────

def test_q_matches_the_text_case_insensitively():
    _cohort()
    for term in (_MARK.lower(), _MARK.upper()):
        body = _list(q=term)
        assert sorted(_labels(body)) == sorted(_NEWEST_FIRST), \
            f"{term!r} did not match the cohort"


def test_q_matches_the_screen_too():
    ids = _cohort()
    body = _list(q=_SCREEN_MARK.lower())
    assert [i["id"] for i in body["items"]] == [ids["screenonly"]]
    assert _MARK.lower() not in body["items"][0]["text"].lower(), \
        "this row must match on `screen` alone or the test proves nothing"


def test_no_match_is_an_empty_page_not_an_error():
    body = _list(q="zqx-nothing-matches-this-anywhere")
    assert body["items"] == []
    assert body["total"] == 0


# ── Equality filters ────────────────────────────────────────────────────────

def test_every_equality_filter_narrows_the_set():
    _cohort()
    cases = [
        ({"status": "New"}, ["zeta", "epsilon", "alpha"]),
        ({"status": "Won't fix"}, ["delta"]),
        ({"kind": "bug"}, ["zeta", "delta", "alpha"]),
        ({"priority": "Urgent"}, ["zeta", "alpha"]),
        ({"severity": "Critical"}, ["zeta", "alpha"]),
        ({"platform": "zqxdroid"}, ["epsilon", "gamma", "alpha"]),
        ({"app_version": "9.9.1"}, ["zeta", "gamma", "alpha"]),
        ({"device_model": "Zqx Tab"}, ["zeta", "gamma"]),
        ({"screen": "ZqxHome"}, ["zeta", "delta", "alpha"]),
        ({"assignee": _ASSIGNEE_A}, ["delta", "alpha"]),
        # Combined, because a filter bar sends all of them at once.
        ({"status": "New", "kind": "bug"}, ["zeta", "alpha"]),
        ({"status": "New", "kind": "idea"}, []),
    ]
    for params, expected in cases:
        body = _marked(**params)
        assert _labels(body) == expected, f"{params} returned the wrong rows"
        assert body["total"] == len(expected), f"{params} miscounted"


def test_an_empty_filter_value_is_not_a_filter():
    """The dashboard's selects send "" for "any"; that must not mean "match the
    rows whose platform is the empty string"."""
    body = _marked(status="", kind="", platform="", assignee="")
    assert _labels(body) == _NEWEST_FIRST


# ── Date range ──────────────────────────────────────────────────────────────

def test_the_date_range_is_inclusive_at_both_ends():
    body = _marked(**{"from": "2026-03-01", "to": "2026-05-01"})
    assert _labels(body) == ["epsilon", "delta", "gamma"]
    assert body["total"] == 3

    assert _labels(_marked(**{"from": "2026-05-01"})) == ["zeta", "epsilon"]
    assert _labels(_marked(**{"to": "2026-02-01"})) == ["beta", "alpha"]


# ── Sorting ─────────────────────────────────────────────────────────────────

def test_sort_and_order_are_honoured():
    assert _labels(_marked(sort="created_at", order="asc")) == \
        list(reversed(_NEWEST_FIRST))
    assert _labels(_marked(sort="created_at", order="desc")) == _NEWEST_FIRST

    # Priority has to sort by what it means, not how it is spelt: "High"
    # alphabetically precedes "Urgent", which is the opposite of triage order.
    top = _labels(_marked(sort="priority", order="desc"))
    assert top[:2] == ["zeta", "alpha"], f"Urgent should lead, got {top}"
    assert top[2] == "delta", f"High should follow Urgent, got {top}"
    assert top[-1] == "epsilon", \
        f"the untriaged row cannot outrank a real priority: {top}"
    assert _labels(_marked(sort="priority", order="asc")) == \
        list(reversed(top))


def test_sorting_survives_paging():
    first = _marked(sort="created_at", order="asc", page=1, page_size=3)
    second = _marked(sort="created_at", order="asc", page=2, page_size=3)
    assert _labels(first) + _labels(second) == list(reversed(_NEWEST_FIRST))


def test_an_unknown_sort_is_never_put_into_the_sql():
    """Either refused or ignored -- but never interpolated. The injection
    string below is the whole reason `sort` is an allow-list."""
    for bad in ("bogus_column", "created_at; DROP TABLE app_feedback",
                "(select 1)", "text--"):
        res = client.get("/api/admin/feedback",
                         params={"q": _MARK, "sort": bad},
                         headers=_headers())
        assert res.status_code in (200, 400), res.text
        if res.status_code == 200:
            assert _labels(res.json()) == _NEWEST_FIRST, \
                f"{bad!r} changed the ordering, so it reached the query"

    # And the table is still there.
    assert _marked()["total"] == 6


def test_an_unknown_order_falls_back_rather_than_reversing_by_accident():
    assert _labels(_marked(sort="created_at", order="sideways")) == \
        _NEWEST_FIRST


# ── Totals, counts and facets ───────────────────────────────────────────────

def test_total_is_the_filtered_count_while_counts_stay_whole_table():
    """The bug this split exists to prevent: the status chips counted the whole
    table while the list showed 500 rows, so the two never agreed."""
    whole = _list()
    narrowed = _marked(status="New")

    assert narrowed["total"] == 3
    assert narrowed["counts"] == whole["counts"], \
        "counts must describe the table, not the filtered page"
    assert set(narrowed["counts"]) == set(main.FEEDBACK_STATUSES), \
        "every status present, zeros included"
    assert narrowed["counts"]["New"] >= narrowed["total"]
    assert whole["total"] >= 7, "an unfiltered total covers the whole table"


def test_facets_list_distinct_values_for_the_filter_bar():
    _cohort()
    facets = _marked()["facets"]
    assert set(facets) == {"platform", "app_version", "device_model", "screen"}
    for name, values in facets.items():
        assert values == sorted(set(values)), \
            f"{name} is not a distinct, sorted list"
        assert all(v for v in values), f"{name} offers a blank option"
    assert {"zqxdroid", "zqxos"} <= set(facets["platform"])
    assert {"9.9.1", "9.9.2", "9.9.3"} <= set(facets["app_version"])
    assert {"Zqx Pixel", "Zqx Phone", "Zqx Tab"} <= set(facets["device_model"])
    assert {"ZqxHome", "ZqxPlanner", "ZqxProfile"} <= set(facets["screen"])


def test_facets_do_not_shrink_as_filters_are_applied():
    """A dropdown that deletes its own other options once you pick one is a
    one-way door: there would be no way back to "any platform"."""
    assert _marked(platform="zqxdroid")["facets"] == _marked()["facets"]


def test_the_list_still_refuses_a_caller_who_is_not_an_admin():
    assert client.get("/api/admin/feedback").status_code == 401


# ── The detail endpoint ─────────────────────────────────────────────────────

def _event(feedback_id, at, field, from_value, to_value):
    db = main.SessionLocal()
    try:
        db.add(main.FeedbackEvent(feedback_id=feedback_id, at=at,
                                  actor=_ADMIN_EMAIL, field=field,
                                  from_value=from_value, to_value=to_value))
        db.commit()
    finally:
        db.close()


def test_detail_returns_the_item_its_events_and_the_installs_other_feedback():
    ids = _cohort()
    # Written out of order, so "oldest first" cannot be insertion order.
    _event(ids["gamma"], "2026-03-05T10:00:00", "status", "New", "Planned")
    _event(ids["gamma"], "2026-03-03T09:00:00", "priority", None, "Normal")

    res = _detail(ids["gamma"])
    assert res.status_code == 200, res.text
    body = res.json()

    assert body["item"]["id"] == ids["gamma"]
    assert body["item"]["priority"] == "Normal"
    assert [e["field"] for e in body["events"]] == ["priority", "status"], \
        "events must come back oldest first"
    assert body["events"][0]["from_value"] is None
    assert body["events"][0]["to_value"] == "Normal"
    assert body["events"][1]["actor"] == _ADMIN_EMAIL
    # gamma and delta share zqx-install-2.
    assert [i["id"] for i in body["install_history"]] == [ids["delta"]]
    assert body["suggested_priority"] in main.FEEDBACK_PRIORITIES


def test_detail_always_carries_a_suggested_priority():
    """Computed from the report, not read back from it: alpha is a Critical
    bug, which suggests Urgent whatever is stored, and epsilon is untriaged
    and not a bug, which still needs a suggestion rather than a null. The
    suggestion's own matrix is covered further down with the helper."""
    ids = _cohort()
    assert _detail(ids["alpha"]).json()["suggested_priority"] == "Urgent"
    assert _detail(ids["epsilon"]).json()["suggested_priority"] == "Normal"


def test_install_history_excludes_the_item_itself():
    ids = _cohort()
    for label in ("alpha", "beta"):
        history = _detail(ids[label]).json()["install_history"]
        assert ids[label] not in [i["id"] for i in history], \
            "a report is not its own history"
    assert [i["id"] for i in _detail(ids["alpha"]).json()["install_history"]] \
        == [ids["beta"]]


def test_install_history_is_newest_first_and_capped_at_twenty():
    install = "zqx-install-busy"
    made = [_feedback(text=f"busy report {n}", install_id=install,
                      created_at=f"2026-08-{n:02d}T00:00:00")
            for n in range(1, 26)]       # 25 reports from one device
    subject = made[0]

    history = _detail(subject).json()["install_history"]
    assert len(history) == 20, "20 is the cap, and 24 others exist"
    assert subject not in [i["id"] for i in history]
    # Newest first, so the cap drops the oldest rather than the newest.
    assert [i["id"] for i in history] == list(reversed(made[-20:]))


def test_a_blank_install_id_has_no_history_rather_than_every_strangers():
    """`install_id` is nullable, and the app's submit schema defaults it to "".
    A blank value means "we do not know which device", not a device -- so
    matching on it would return every other anonymous report as this one's
    history and group unrelated testers together."""
    # Two blank-install rows, so there is something wrong to match.
    blank = [_feedback(text="blank install a", install_id="",
                       created_at="2026-09-01T00:00:00"),
             _feedback(text="blank install b", install_id="",
                       created_at="2026-09-02T00:00:00")]
    null_install = _feedback(text="null install", install_id=None,
                             created_at="2026-09-03T00:00:00")

    for fid in blank + [null_install]:
        assert _detail(fid).json()["install_history"] == [], \
            "a blank install is not a device and has no history"

    assert _detail(blank[0]).json()["item"]["install_id"] == ""
    assert _detail(null_install).json()["item"]["install_id"] is None, \
        "a null install must stay null, not be coerced to a string"


def test_detail_never_returns_the_address_behind_a_signed_in_report():
    tester = "zqx_tester@test.com"
    fid = _feedback(text="signed-in report", user_email=tester,
                    install_id="zqx-install-signed")
    res = _detail(fid)
    assert res.status_code == 200, res.text
    assert res.json()["item"]["from_account"] is True
    assert tester not in res.text


def test_detail_404s_on_an_unknown_id():
    assert _detail(99999999).status_code == 404


def test_detail_refuses_a_caller_who_is_not_an_admin():
    assert client.get("/api/admin/feedback/1").status_code == 401


# ── The workflow: PATCH, events and the SLA stamps ──────────────────────────
#
# These tests build their own rows rather than patching the cohort: the cohort
# is module state the list and detail tests above read, and triaging one of its
# rows would change what those assert.

# One account of every kind the assignee check has to tell apart.
_ASSIGNABLE = "zqx_active_admin@test.com"
_SUSPENDED_ADMIN = "zqx_suspended_admin@test.com"
_PLAIN_USER = "zqx_plain_user@test.com"

_ANCIENT = "2000-01-01T00:00:00"      # a stamp no test run can produce


def _accounts():
    """The three accounts idempotently, so assignment has something to check
    against -- an Active Admin, an Admin who is suspended, and a plain user."""
    db = main.SessionLocal()
    try:
        for email, name, role, status in (
                (_ASSIGNABLE, "zqxactiveadmin", "Admin", "Active"),
                (_SUSPENDED_ADMIN, "zqxsuspendedadmin", "Admin", "Suspended"),
                (_PLAIN_USER, "zqxplainuser", "User", "Active")):
            if not db.query(main.User).filter(
                    main.User.email == email).first():
                db.add(main.User(user_name=name, email=email, role=role,
                                 status=status))
        db.commit()
    finally:
        db.close()


def _patch(feedback_id, **payload):
    return client.patch(f"/api/admin/feedback/{feedback_id}", json=payload,
                        headers=_headers())


def _row(feedback_id):
    db = main.SessionLocal()
    try:
        return db.query(main.AppFeedback).filter(
            main.AppFeedback.id == feedback_id).first()
    finally:
        db.close()


def _set(feedback_id, **fields):
    """Columns written straight onto the row, around the endpoint.

    Used to plant `_ANCIENT` in a stamp: two patches in one test can land in
    the same microsecond, and then "was not overwritten" and "was rewritten
    with the same value" look identical.
    """
    db = main.SessionLocal()
    try:
        (db.query(main.AppFeedback)
         .filter(main.AppFeedback.id == feedback_id)
         .update(fields, synchronize_session=False))
        db.commit()
    finally:
        db.close()


def _events_for(feedback_id) -> list:
    """(field, from_value, to_value) in the order they were written."""
    db = main.SessionLocal()
    try:
        return [(e.field, e.from_value, e.to_value)
                for e in db.query(main.FeedbackEvent)
                .filter(main.FeedbackEvent.feedback_id == feedback_id)
                .order_by(main.FeedbackEvent.id.asc()).all()]
    finally:
        db.close()


def test_a_patch_writes_one_event_per_changed_field():
    fid = _feedback(text="zqx patch three fields", status="New")
    res = _patch(fid, status="Planned", priority="High", severity="Major")
    assert res.status_code == 200, res.text

    events = _events_for(fid)
    assert len(events) == 3, f"one event per changed field, got {events}"
    assert ("status", "New", "Planned") in events
    assert ("priority", None, "High") in events
    assert ("severity", None, "Major") in events

    db = main.SessionLocal()
    try:
        written = (db.query(main.FeedbackEvent)
                   .filter(main.FeedbackEvent.feedback_id == fid).all())
        assert {e.actor for e in written} == {_ADMIN_EMAIL}, \
            "the event has to name the admin who made the change"
        assert all(e.at for e in written), \
            "an event without a time is not history"
    finally:
        db.close()


def test_a_field_set_to_the_value_it_already_has_writes_no_event():
    """Otherwise the history fills with "status: New -> New" from every save of
    a form that posts all its fields, and the real changes are lost in it."""
    fid = _feedback(text="zqx patch no-op", status="New", priority="High")

    assert _patch(fid, status="New", priority="High").status_code == 200
    assert _events_for(fid) == [], "nothing changed, so nothing happened"

    assert _patch(fid, status="New", priority="Urgent").status_code == 200
    assert [e[0] for e in _events_for(fid)] == ["priority"], \
        "only the field that actually moved belongs in the history"


def test_a_patch_leaves_the_fields_it_did_not_mention_alone():
    fid = _feedback(text="zqx partial patch", status="New")
    assert _patch(fid, admin_note="triaged", priority="High", severity="Minor",
                  resolution="clamped the zoom", fixed_in="1.0.0+44"
                  ).status_code == 200

    assert _patch(fid, status="Fixed").status_code == 200
    row = _row(fid)
    assert (row.admin_note, row.priority, row.severity, row.resolution,
            row.fixed_in) == ("triaged", "High", "Minor", "clamped the zoom",
                              "1.0.0+44"), \
        "setting a status wiped a field the request never mentioned"


def test_the_first_response_stamp_is_set_once_and_never_overwritten():
    """It measures how long a tester waited for anyone to react. Rewriting it
    on every later edit would turn that into "time since the last edit", which
    is a number nobody asked for and which always looks good."""
    fid = _feedback(text="zqx first response")
    assert _row(fid).first_response_at is None, \
        "untouched is unmeasured, which is not a timestamp"

    assert _patch(fid, status="Planned").status_code == 200
    assert _row(fid).first_response_at, "the first admin change is the response"

    _set(fid, first_response_at=_ANCIENT)
    for payload in ({"priority": "High"}, {"status": "Fixed"},
                    {"admin_note": "shipped"}):
        assert _patch(fid, **payload).status_code == 200
        assert _row(fid).first_response_at == _ANCIENT, \
            f"{payload} moved the first-response stamp"


def test_resolved_at_is_stamped_on_a_resolving_status_and_cleared_on_reopen():
    fid = _feedback(text="zqx resolved stamp")
    assert _row(fid).resolved_at is None

    for resolving in ("Fixed", "Won't fix"):
        assert _patch(fid, status=resolving).status_code == 200
        assert _row(fid).resolved_at, f"{resolving} is a resolution"

        for reopened in ("New", "Planned"):
            assert _patch(fid, status=reopened).status_code == 200
            assert _row(fid).resolved_at is None, (
                f"{reopened} is open again -- a resolution time left behind "
                f"would make it look closed in every report")
            assert _patch(fid, status=resolving).status_code == 200


def test_resolved_at_is_not_restamped_when_the_status_does_not_move():
    fid = _feedback(text="zqx resolved restamp", status="Fixed")
    _set(fid, resolved_at=_ANCIENT)

    res = _patch(fid, status="Fixed", admin_note="still fixed")
    assert res.status_code == 200, res.text
    assert _row(fid).resolved_at == _ANCIENT, \
        "the status did not move, so the resolution time did not either"


def test_updated_at_moves_on_every_change_and_only_on_a_change():
    fid = _feedback(text="zqx updated stamp")
    assert _row(fid).updated_at is None

    assert _patch(fid, admin_note="looking at it").status_code == 200
    assert _row(fid).updated_at, "a change the row kept has a time"

    _set(fid, updated_at=_ANCIENT)
    assert _patch(fid, admin_note="still looking").status_code == 200
    assert _row(fid).updated_at != _ANCIENT, "the second change moved nothing"

    _set(fid, updated_at=_ANCIENT)
    assert _patch(fid, admin_note="still looking").status_code == 200
    assert _row(fid).updated_at == _ANCIENT, \
        "a patch that changed nothing is not an update"


def test_only_an_active_admin_can_be_assigned():
    """Assignment is the one field here that names a person, and the picker is
    built from the Active Admin list -- so anything else arriving in it is a
    stale dashboard or a hand-made request, not a choice someone made."""
    _accounts()
    fid = _feedback(text="zqx assignment")

    assert _patch(fid, assignee_email=_ASSIGNABLE).status_code == 200
    assert _row(fid).assignee_email == _ASSIGNABLE

    for bad in (_SUSPENDED_ADMIN, _PLAIN_USER, "zqx_nobody@test.com", "x"):
        res = _patch(fid, assignee_email=bad)
        assert res.status_code == 400, f"{bad} was accepted as an assignee"
        assert _row(fid).assignee_email == _ASSIGNABLE, \
            f"the rejected patch for {bad} still changed the row"


def test_null_unassigns_rather_than_being_ignored():
    _accounts()
    fid = _feedback(text="zqx unassign", assignee_email=_ASSIGNABLE)

    res = _patch(fid, assignee_email=None)
    assert res.status_code == 200, res.text
    assert _row(fid).assignee_email is None, "there must be a way back to nobody"
    assert ("assignee_email", _ASSIGNABLE, None) in _events_for(fid)


def test_priority_and_severity_must_come_from_the_vocabulary():
    fid = _feedback(text="zqx vocabulary")
    for payload in ({"priority": "Kinda urgent"}, {"priority": "urgent"},
                    {"severity": "Annoying"}, {"severity": "critical"}):
        res = _patch(fid, **payload)
        assert res.status_code == 400, f"{payload} was accepted"
    row = _row(fid)
    assert (row.priority, row.severity) == (None, None)
    assert _events_for(fid) == [], "a refused patch writes no history"

    for value in main.FEEDBACK_PRIORITIES:
        assert _patch(fid, priority=value).status_code == 200, value
    for value in main.FEEDBACK_SEVERITIES:
        assert _patch(fid, severity=value).status_code == 200, value


def test_free_text_on_a_patch_is_sanitised_and_capped():
    fid = _feedback(text="zqx resolution text")
    res = _patch(fid, resolution="clamped <script>alert(1)</script> the zoom")
    assert res.status_code == 200, res.text
    assert "<script" not in res.json()["item"]["resolution"]

    long = _patch(fid, resolution="x" * 900)
    assert long.status_code == 200, long.text
    assert len(long.json()["item"]["resolution"]) == 500, \
        "resolution is capped like admin_note"


def test_a_patch_to_an_unknown_id_is_a_404():
    assert _patch(99999999, status="Planned", priority="High").status_code == 404
    assert _events_for(99999999) == []


# ── Bulk edits ──────────────────────────────────────────────────────────────

def _bulk(ids, **patch):
    return client.post("/api/admin/feedback/bulk",
                       json={"ids": ids, "patch": patch}, headers=_headers())


def _audits(action: str) -> list:
    db = main.SessionLocal()
    try:
        return [(a.target, a.detail) for a in db.query(main.AuditLog)
                .filter(main.AuditLog.action == action)
                .order_by(main.AuditLog.id.asc()).all()]
    finally:
        db.close()


def test_bulk_applies_one_patch_across_many_rows():
    fids = [_feedback(text=f"zqx bulk {n}", status="New") for n in range(3)]
    res = _bulk(fids, status="Planned", priority="High")
    assert res.status_code == 200, res.text
    assert res.json() == {"updated": 3}

    for fid in fids:
        row = _row(fid)
        assert (row.status, row.priority) == ("Planned", "High")
        fields = sorted(e[0] for e in _events_for(fid))
        assert fields == ["priority", "status"], \
            "a bulk change is history on each row, same as a single patch"
        assert row.updated_at and row.first_response_at


def test_bulk_counts_the_rows_that_changed_and_skips_unknown_ids():
    """A selection is made in a browser against a list that may be seconds
    old. One row purged in between must not throw away the other changes."""
    already = _feedback(text="zqx bulk already", status="Planned")
    moving = _feedback(text="zqx bulk moving", status="New")

    res = _bulk([already, moving, 99999999], status="Planned")
    assert res.status_code == 200, res.text
    assert res.json()["updated"] == 1, (
        "one row was already in that status and one id does not exist, so "
        "exactly one row changed")
    assert _row(moving).status == "Planned"
    assert _events_for(already) == []


def test_bulk_is_capped_at_two_hundred_ids():
    assert main.FEEDBACK_BULK_MAX == 200
    fid = _feedback(text="zqx bulk cap", status="New")

    spare = list(range(10 ** 7, 10 ** 7 + 200))      # ids that do not exist
    over = _bulk([fid] + spare, status="Planned")
    assert over.status_code == 422, over.text
    assert _row(fid).status == "New", "a refused bulk changed a row anyway"

    exactly = _bulk([fid] + spare[:199], status="Planned")
    assert exactly.status_code == 200, exactly.text
    assert exactly.json()["updated"] == 1


def test_bulk_validates_the_whole_patch_before_touching_any_row():
    _accounts()
    fids = [_feedback(text=f"zqx bulk invalid {n}") for n in range(2)]
    for payload in ({"status": "Shipped-ish"}, {"priority": "Kinda urgent"},
                    {"severity": "Annoying"},
                    {"assignee_email": _SUSPENDED_ADMIN},
                    {"status": "Planned", "priority": "Kinda urgent"}):
        res = _bulk(fids, **payload)
        assert res.status_code == 400, f"{payload} was accepted"

    for fid in fids:
        row = _row(fid)
        assert (row.status, row.priority, row.severity, row.assignee_email) \
            == ("New", None, None, None), \
            "a refused bulk half-applied itself"
        assert _events_for(fid) == []


def test_bulk_can_assign_and_unassign_like_the_single_patch():
    _accounts()
    fids = [_feedback(text=f"zqx bulk assign {n}") for n in range(2)]
    assert _bulk(fids, assignee_email=_ASSIGNABLE).json() == {"updated": 2}
    assert [_row(f).assignee_email for f in fids] == [_ASSIGNABLE] * 2

    assert _bulk(fids, assignee_email=None).json() == {"updated": 2}
    assert [_row(f).assignee_email for f in fids] == [None, None]


def test_bulk_is_audited_once_with_the_count_not_once_per_row():
    """One audit row per feedback row would bury every other action of the day
    under a single click."""
    fids = [_feedback(text=f"zqx bulk audit {n}") for n in range(3)]
    before = len(_audits("feedback_bulk_update"))

    assert _bulk(fids, status="Planned").status_code == 200
    after = _audits("feedback_bulk_update")
    assert len(after) == before + 1, "one audit row per bulk call"
    assert after[-1][0] == "3", "the audit has to say how many rows moved"


def test_bulk_refuses_a_caller_who_is_not_an_admin():
    assert client.post("/api/admin/feedback/bulk",
                       json={"ids": [1], "patch": {"status": "Planned"}}
                       ).status_code == 401


# ── The assignee picker ─────────────────────────────────────────────────────

def test_the_assignee_list_is_active_admins_only():
    _accounts()
    res = client.get("/api/admin/feedback/assignees", headers=_headers())
    assert res.status_code == 200, res.text
    body = res.json()

    emails = [a["email"] for a in body]
    assert _ASSIGNABLE in emails
    assert _ADMIN_EMAIL in emails
    assert _SUSPENDED_ADMIN not in emails, \
        "an admin who cannot sign in cannot own work"
    assert _PLAIN_USER not in emails, "assignment is to an admin, not a user"
    assert len(emails) == len(set(emails))

    assert all(set(a) == {"email", "user_name"} for a in body), \
        "nothing else about an account belongs in a picker"
    names = [a["user_name"] for a in body]
    assert names == sorted(names, key=lambda n: (n or "")), \
        "the picker is sorted by the name it shows"


def test_the_assignee_route_is_not_swallowed_by_the_detail_route():
    """`/assignees` is a literal segment under the same prefix as
    /api/admin/feedback/{id}. If the id route caught it, this would be a 422
    about an unparseable integer or a 404, not a list."""
    res = client.get("/api/admin/feedback/assignees", headers=_headers())
    assert res.status_code == 200, res.text
    assert isinstance(res.json(), list)


def test_the_assignee_list_refuses_a_caller_who_is_not_an_admin():
    assert client.get("/api/admin/feedback/assignees").status_code == 401


# ── The priority suggestion ─────────────────────────────────────────────────

def test_suggest_priority_over_the_matrix_and_its_boundaries():
    cases = [
        # kind,     severity,    same_screen_count, expected
        ("bug",     "Critical",  0,  "Urgent"),
        ("bug",     "Major",     0,  "High"),
        ("bug",     "Minor",     0,  "Normal"),
        ("bug",     "Cosmetic",  0,  "Low"),
        ("bug",     None,        0,  "Normal"),   # nobody has set one yet
        ("bug",     "Nonsense",  0,  "Normal"),   # a value from an old client
        ("idea",    "Critical",  0,  "Normal"),   # not something broken
        ("other",   None,        0,  "Normal"),
        ("praise",  None,        0,  "Low"),
        ("praise",  "Critical",  0,  "Low"),
        # Either side of both cluster thresholds.
        ("bug",     "Cosmetic",  4,  "Low"),
        ("bug",     "Cosmetic",  5,  "Normal"),
        ("bug",     "Minor",     5,  "High"),
        ("bug",     "Minor",     14, "High"),
        ("bug",     "Minor",     15, "Urgent"),
        ("bug",     "Major",     15, "Urgent"),
        ("bug",     "Critical",  99, "Urgent"),   # already at the top
        # A non-bug cannot out-rank a real bug however busy its screen is.
        ("idea",    None,        99, "Normal"),
        ("other",   "Critical",  99, "Normal"),
        ("praise",  None,        99, "Normal"),
    ]
    for kind, severity, count, expected in cases:
        got = main.suggest_priority(kind, severity, count)
        assert got == expected, \
            f"({kind}, {severity}, {count}) suggested {got}, not {expected}"


def test_suggest_priority_always_answers_with_a_real_priority():
    """It feeds a select whose options are FEEDBACK_PRIORITIES, and the three
    inputs come from rows that may have been written by any build."""
    for kind in main.FEEDBACK_KINDS + ("made-up", "", None):
        for severity in main.FEEDBACK_SEVERITIES + (None, "", "made-up"):
            for count in (-1, 0, 1, 5, 15, 10 ** 6):
                got = main.suggest_priority(kind, severity, count)
                assert got in main.FEEDBACK_PRIORITIES, (kind, severity, count)


def test_the_detail_suggestion_rises_with_recent_reports_on_the_same_screen():
    screen = "ZqxClusterScreen"
    now = datetime.now().isoformat()
    subject = _feedback(text="zqx cluster subject", kind="bug",
                        severity="Minor", screen=screen, created_at=now)
    assert _detail(subject).json()["suggested_priority"] == "Normal", \
        "one Minor bug on a quiet screen is a Normal"

    for n in range(4):
        _feedback(text=f"zqx cluster {n}", screen=screen, created_at=now)
    assert _detail(subject).json()["suggested_priority"] == "High", \
        "five recent reports on one screen is a pattern, not an afternoon"


def test_old_reports_on_the_same_screen_are_not_a_cluster():
    screen = "ZqxStaleScreen"
    subject = _feedback(text="zqx stale subject", kind="bug", severity="Minor",
                        screen=screen, created_at=datetime.now().isoformat())
    for n in range(10):
        _feedback(text=f"zqx stale {n}", screen=screen,
                  created_at="2020-01-01T00:00:00")

    assert _detail(subject).json()["suggested_priority"] == "Normal", \
        "a screen nobody has reported in years is not a live problem"


def test_reading_a_report_never_writes_the_suggestion_onto_it():
    """A suggestion is advice and a stored priority is a decision. If reading
    the detail page quietly turned the first into the second, every untriaged
    row would look triaged the moment somebody opened it."""
    fid = _feedback(text="zqx advisory only", kind="bug", severity="Critical",
                    screen="ZqxAdvisoryScreen", priority="Low")
    body = _detail(fid).json()

    assert body["suggested_priority"] == "Urgent"
    assert body["item"]["priority"] == "Low", "the stored decision still wins"
    row = _row(fid)
    assert row.priority == "Low", "the suggestion was written to the row"
    assert row.updated_at is None and row.first_response_at is None, \
        "reading a report is not an admin action on it"


# ── CSV export ──────────────────────────────────────────────────────────────

def _export(**params):
    return client.get("/api/admin/feedback/export.csv", params=params,
                      headers=_headers())


def _csv_rows(res) -> list:
    assert res.status_code == 200, res.text
    return list(csv.reader(io.StringIO(res.text)))


def test_the_export_is_a_csv_attachment_with_a_header_row():
    _cohort()
    res = _export(q=_MARK)
    assert res.status_code == 200, res.text
    assert res.headers["content-type"].startswith("text/csv")
    disposition = res.headers["content-disposition"]
    assert disposition.startswith("attachment"), disposition
    assert ".csv" in disposition

    rows = _csv_rows(res)
    assert rows[0] == list(main._FEEDBACK_EXPORT_COLUMNS)
    assert "user_email" not in rows[0], \
        "the file would carry testers' addresses out of the backend"
    assert len(rows) == 7, "the header and the six cohort rows"


def test_the_export_honours_the_same_filters_as_the_list():
    _cohort()
    assert len(_csv_rows(_export(q=_MARK))) == 7

    narrowed = _csv_rows(_export(q=_MARK, status="New"))
    assert len(narrowed) == 4, "the header and the three New rows"
    status = narrowed[0].index("status")
    assert {r[status] for r in narrowed[1:]} == {"New"}

    assert len(_csv_rows(_export(q=_MARK, **{"from": "2026-05-01"}))) == 3
    assert len(_csv_rows(_export(q=_MARK, platform="zqxdroid"))) == 4


def test_the_only_address_in_the_export_is_an_assignees():
    _cohort()
    rows = _csv_rows(_export(q=_MARK))
    header = rows[0]
    assignee = header.index("assignee_email")

    assert any("@" in r[assignee] for r in rows[1:]), \
        "this proves nothing unless some row does carry an assignee"
    for row in rows[1:]:
        for n, cell in enumerate(row):
            if n == assignee:
                continue
            assert "@" not in cell, f"an address in the {header[n]} column"

    account = header.index("from_account")
    assert {r[account] for r in rows[1:]} <= {"yes", "no"}, \
        "from_account answers 'can this be replied to', not 'by whom'"


def test_the_export_is_capped(monkeypatch):
    assert main.FEEDBACK_EXPORT_MAX == 50000, \
        "the cap production actually runs with"
    _cohort()
    monkeypatch.setattr(main, "FEEDBACK_EXPORT_MAX", 2)

    rows = _csv_rows(_export(q=_MARK))
    assert len(rows) == 3, "the header and the two rows the cap allows"


def test_a_chunk_boundary_neither_drops_nor_repeats_a_row(monkeypatch):
    """The generator flushes its buffer every chunk; an off-by-one there would
    repeat a chunk's rows or lose the last partial one -- and with the default
    chunk of 500 no test cohort would ever reach the boundary to find out."""
    _cohort()
    whole = _csv_rows(_export(q=_MARK))
    for chunk in (1, 2, 3, 5, 6, 7):
        monkeypatch.setattr(main, "FEEDBACK_EXPORT_CHUNK", chunk)
        assert _csv_rows(_export(q=_MARK)) == whole, f"chunk size {chunk}"


def test_the_export_refuses_a_caller_who_is_not_an_admin():
    assert client.get("/api/admin/feedback/export.csv").status_code == 401


# ── Review findings: the three majors from .claude/workflow/.../review.md ────

def test_a_search_term_treats_like_wildcards_as_literal_characters():
    """`%` and `_` are LIKE wildcards, so an unescaped term searched for
    something other than what was typed: `q=%` returned the whole table, and a
    snake_case screen name matched any character where the underscore was.
    Parameterised throughout -- a wrong-results bug, not an injection."""
    _feedback(text=f"{_MARK} battery at 100% on arrival", screen="ZqxPct")
    _feedback(text=f"{_MARK} crash on trip_notes", screen="ZqxUnd")
    _feedback(text=f"{_MARK} nothing special here", screen="ZqxPlain")

    everything = _list(q=_MARK)["total"]
    assert everything >= 3

    # A wildcard typed by a person is a character they want to find.
    assert _list(q="100%")["total"] == 1
    assert _list(q="trip_notes")["total"] == 1
    # The bug: these used to match every row in the table.
    assert _list(q="%")["total"] < everything
    assert _list(q="_")["total"] < everything
    # And the underscore must not stand in for an arbitrary character.
    assert _list(q="trip_notes")["total"] == 1
    assert _list(q="tripXnotes")["total"] == 0


def test_an_unreadable_date_bound_is_refused_rather_than_silently_filtering():
    """created_at is an ISO string compared as a string, so a date the server
    cannot read does not error -- it filters. Anything sorting above "9" (a
    `2026/10/01` typo, a UK-format `01-10-2026`) excluded every row and the
    operator saw an empty queue and concluded there was no work."""
    _feedback(created_at="2026-05-05T12:00:00")

    for bad in ("not-a-date", "2026/10/01", "01-10-2026", "yesterday"):
        res = client.get("/api/admin/feedback", params={"from": bad},
                         headers=_headers())
        assert res.status_code == 400, f"{bad!r} should be refused, got {res.status_code}"
        assert "from" in res.json()["detail"]

    res = client.get("/api/admin/feedback", params={"to": "31-12-2026"},
                     headers=_headers())
    assert res.status_code == 400
    assert "to" in res.json()["detail"]

    # The readable forms both still work: a bare date and a full timestamp.
    assert _list(**{"from": "2026-05-01", "to": "2026-05-31"})["total"] >= 1
    assert _list(**{"from": "2026-05-05T00:00:00"})["total"] >= 1


def _audit_rows(action: str) -> list:
    db = main.SessionLocal()
    try:
        return (db.query(main.AuditLog)
                .filter(main.AuditLog.action == action)
                .order_by(main.AuditLog.id.desc()).all())
    finally:
        db.close()


def test_exporting_the_csv_is_written_to_the_audit_trail():
    """The one request that can carry the whole table out of the backend --
    tester free-text, admin notes, device models, install ids -- used to leave
    no trace, while every mutation beside it was audited and the Security
    panel is built on that trail."""
    _feedback(text=f"{_MARK} exportable", platform="zqxdroid")
    before = len(_audit_rows("feedback_export"))

    res = client.get("/api/admin/feedback/export.csv",
                     params={"platform": "zqxdroid"}, headers=_headers())
    assert res.status_code == 200
    assert res.text.splitlines()[0].startswith("id,created_at,")

    after = _audit_rows("feedback_export")
    assert len(after) == before + 1, "the export must leave an audit record"
    # The record says what was taken, not merely that something was.
    assert "platform=zqxdroid" in (after[0].target or "")
    assert after[0].actor == _ADMIN_EMAIL


def test_an_unfiltered_export_is_recorded_as_the_whole_table():
    before = len(_audit_rows("feedback_export"))
    assert client.get("/api/admin/feedback/export.csv",
                      headers=_headers()).status_code == 200
    after = _audit_rows("feedback_export")
    assert len(after) == before + 1
    assert after[0].target == "no filter"
