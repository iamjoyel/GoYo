"""Account-ID ownership: an address is not an owner.

An admin login-email change used to move users.email and the login codes and
nothing else, so the renamed admin lost their trips, wallet and chats, and the
next account to register the old address inherited them. These tests pin the
fix (design: .claude/workflow/account-id-ownership/design.md):

  * every column that names a person by address is classified -- OWNED (owned
    by users.id), MOVED (re-keyed by a rename) or HISTORY (kept as written) --
    so a new table cannot quietly reopen the bug;
  * legacy rows are assigned only on positive evidence and otherwise
    quarantined for the owner, for good;
  * the decisive one: a renamed admin keeps everything, and a brand-new user
    registering the old address starts empty.
"""
import os
import re

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_account_ownership.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

from sqlalchemy import String

import main

# A column whose name says it holds somebody's address.
_PERSON_REF = re.compile(
    r"email|_by$|^actor$|^user_[ab]$|^target$|assigned_to|uploaded_by")
_KINDS = {"ACCOUNT", "OWNED", "MOVED", "HISTORY"}


def _person_ref_columns():
    for table in main.Base.metadata.sorted_tables:
        for col in table.columns:
            if isinstance(col.type, String) and _PERSON_REF.search(col.name):
                yield table.name, col.name


def _registry():
    return {(model.__tablename__, column): kind
            for model, column, kind in main.ACCOUNT_EMAIL_COLUMNS}


def test_every_person_reference_column_is_classified():
    registry = _registry()
    missing = sorted(set(_person_ref_columns()) - set(registry))
    assert not missing, (
        "these columns hold an address but say nothing about what a rename or "
        "a re-registration does with it -- add them to ACCOUNT_EMAIL_COLUMNS: "
        f"{missing}")


def test_the_registry_names_only_real_columns_and_known_kinds():
    for model, column, kind in main.ACCOUNT_EMAIL_COLUMNS:
        assert kind in _KINDS, (model.__tablename__, column, kind)
        assert column in model.__table__.columns, (
            f"{model.__tablename__}.{column} is registered but does not exist")


def test_owned_tables_are_the_eleven_in_the_design():
    assert {m.__tablename__ for m in main.OWNED_MODELS} == {
        "saved_itineraries", "saved_places", "place_visits", "visit_photos",
        "place_ratings", "user_coins", "generated_itineraries",
        "behaviour_events", "user_preference_profiles", "login_events",
        "app_feedback"}


# ── Stage a: the columns, states, indexes and keys ──────────────────────────

import pytest
from sqlalchemy import create_engine, inspect, text
from sqlalchemy.exc import IntegrityError

_OWNED_TABLES = ["saved_itineraries", "saved_places", "place_visits",
                 "visit_photos", "place_ratings", "user_coins",
                 "generated_itineraries", "behaviour_events",
                 "user_preference_profiles", "login_events", "app_feedback"]
_UNIQUE_OWNER_INDEXES = {
    "ux_user_coins_owner": ("user_coins", ["user_id"]),
    "ux_user_preference_profiles_owner": ("user_preference_profiles", ["user_id"]),
    "ux_saved_places_owner": ("saved_places", ["user_id", "place_id"]),
    "ux_place_visits_owner": ("place_visits", ["user_id", "place_id"]),
    "ux_place_ratings_owner": ("place_ratings", ["user_id", "place_id"]),
}


@pytest.fixture
def old_database(tmp_path):
    """A database shaped like production before this change: every table the
    in-place migration touches, with none of the columns it adds."""
    eng = create_engine(f"sqlite:///{tmp_path / 'old.db'}")
    with eng.connect() as conn:
        conn.execute(text("CREATE TABLE users (id INTEGER PRIMARY KEY, "
                          "email VARCHAR UNIQUE)"))
        conn.execute(text("CREATE TABLE places (id INTEGER PRIMARY KEY)"))
        conn.execute(text("CREATE TABLE app_feedback (id INTEGER PRIMARY KEY, "
                          "user_email VARCHAR, platform VARCHAR, "
                          "device_model VARCHAR, screen VARCHAR)"))
        conn.execute(text("CREATE TABLE deleted_accounts (id INTEGER PRIMARY KEY, "
                          "email VARCHAR)"))
        for table in _OWNED_TABLES:
            if table == "app_feedback":
                continue
            unique = " UNIQUE" if table in ("user_coins",
                                            "user_preference_profiles") else ""
            conn.execute(text(f"CREATE TABLE {table} (id INTEGER PRIMARY KEY, "
                              f"user_email VARCHAR{unique}, place_id INTEGER)"))
        conn.commit()
        main._run_additive_migrations(conn, True)
    yield eng
    eng.dispose()


def test_an_old_database_gains_every_owner_column(old_database):
    insp = inspect(old_database)
    for table in _OWNED_TABLES:
        cols = {c["name"] for c in insp.get_columns(table)}
        assert {"user_id", "owner_state"} <= cols, table
    assert "seal_version" in {c["name"] for c in insp.get_columns("user_coins")}
    assert "user_id" in {c["name"] for c in insp.get_columns("deleted_accounts")}
    assert "email_since" in {c["name"] for c in insp.get_columns("users")}


def test_an_old_database_gains_the_owner_indexes(old_database):
    insp = inspect(old_database)
    for table in _OWNED_TABLES:
        names = {i["name"] for i in insp.get_indexes(table)}
        assert f"ix_{table}_user_id" in names, table
    for name, (table, cols) in _UNIQUE_OWNER_INDEXES.items():
        found = {i["name"]: i for i in insp.get_indexes(table)}
        assert name in found, name
        assert found[name]["unique"] and found[name]["column_names"] == cols


def test_the_migration_is_a_no_op_the_second_time(old_database):
    before = {t: sorted(c["name"] for c in inspect(old_database).get_columns(t))
              for t in _OWNED_TABLES}
    with old_database.connect() as conn:
        main._run_additive_migrations(conn, True)
    after = {t: sorted(c["name"] for c in inspect(old_database).get_columns(t))
             for t in _OWNED_TABLES}
    assert before == after


def test_one_wallet_per_owner_but_any_number_unowned(old_database):
    with old_database.connect() as conn:
        conn.execute(text("INSERT INTO users (id, email) VALUES (1, 'a@x.io')"))
        conn.execute(text("INSERT INTO user_coins (user_email, user_id) "
                          "VALUES ('a@x.io', 1)"))
        conn.execute(text("INSERT INTO user_coins (user_email) VALUES ('q1@x.io')"))
        conn.execute(text("INSERT INTO user_coins (user_email) VALUES ('q2@x.io')"))
        conn.commit()
        with pytest.raises(IntegrityError):
            conn.execute(text("INSERT INTO user_coins (user_email, user_id) "
                              "VALUES ('A@x.io', 1)"))
        conn.rollback()


def test_one_save_visit_and_rating_per_owner_and_place(old_database):
    for table in ("saved_places", "place_visits", "place_ratings"):
        with old_database.connect() as conn:
            conn.execute(text(f"INSERT INTO {table} (user_id, place_id) VALUES (7, 3)"))
            conn.execute(text(f"INSERT INTO {table} (user_id, place_id) VALUES (7, 4)"))
            conn.execute(text(f"INSERT INTO {table} (user_id, place_id) VALUES (NULL, 3)"))
            conn.execute(text(f"INSERT INTO {table} (user_id, place_id) VALUES (NULL, 3)"))
            conn.commit()
            with pytest.raises(IntegrityError):
                conn.execute(text(f"INSERT INTO {table} (user_id, place_id) VALUES (7, 3)"))
            conn.rollback()


def test_the_live_models_carry_the_owner_columns_and_new_tables():
    for model in main.OWNED_MODELS:
        cols = model.__table__.columns
        assert "user_id" in cols and "owner_state" in cols, model.__tablename__
        assert [fk.column.table.name for fk in cols["user_id"].foreign_keys] == ["users"]
    tables = set(inspect(main.engine).get_table_names())
    assert {"ownership_reviews", "address_events"} <= tables


# ── Stage b: the backfill assigns only on evidence ──────────────────────────

import uuid
from datetime import date

import account_ownership as ao


@pytest.fixture(autouse=True)
def _idle_maintenance(monkeypatch):
    """main starts its maintenance thread at import; within a minute it would
    sweep (and erase from) this test database mid-test."""
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda *a, **k: {})


def _addr(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@own.test"


def _user(db, email, joined="Nov 10, 2026", status="Active"):
    u = main.User(user_name=f"u{uuid.uuid4().hex[:12]}", email=email,
                  role="User", status=status, joined=joined)
    db.add(u)
    db.commit()
    return u


def _trip(db, email, created_at):
    t = main.SavedItinerary(user_email=email, name="t", created_at=created_at,
                            payload_json="{}", plan_json="{}")
    db.add(t)
    db.commit()
    return t


def _reviews(db, table, row_id):
    return (db.query(main.OwnershipReview)
            .filter(main.OwnershipReview.table_name == table,
                    main.OwnershipReview.row_id == row_id).all())


@pytest.fixture
def db():
    s = main.SessionLocal()
    yield s
    s.close()


def _settle(db):
    out = main.backfill_account_ownership(db)
    db.expire_all()
    return out


def test_a_trip_written_after_the_holder_arrived_is_theirs(db):
    a = _addr("after")
    u = _user(db, a, joined="Nov 10, 2026")
    t = _trip(db, a, "2026-11-12 09:30")
    _settle(db)
    assert (t.user_id, t.owner_state) == (u.id, "owned")


def test_a_row_nobody_holds_stays_quarantined_even_after_the_address_is_registered(db):
    a = _addr("orphan")
    t = _trip(db, a, "2026-11-12 09:30")
    _settle(db)
    assert (t.user_id, t.owner_state) == (None, "quarantined")
    assert [r.reason for r in _reviews(db, "saved_itineraries", t.id)] == ["no_account"]

    _user(db, a, joined="Nov 01, 2026")     # somebody takes the address later
    _settle(db)
    assert (t.user_id, t.owner_state) == (None, "quarantined")
    assert len(_reviews(db, "saved_itineraries", t.id)) == 1   # listed once


def test_an_address_matching_two_accounts_is_not_guessed(db):
    a = _addr("dup")
    _user(db, a)
    _user(db, a.upper())
    t = _trip(db, a, "2026-11-12 09:30")
    _settle(db)
    assert t.owner_state == "quarantined"
    assert _reviews(db, "saved_itineraries", t.id)[0].reason == "several_accounts"


def test_a_row_older_than_the_account_is_not_inherited(db):
    a = _addr("old")
    _user(db, a, joined="Nov 10, 2026")
    t = _trip(db, a, "2026-11-05 09:30")
    _settle(db)
    assert t.owner_state == "quarantined"
    assert _reviews(db, "saved_itineraries", t.id)[0].reason == "predates_account"


def test_a_same_day_row_needs_the_address_never_to_have_changed_hands(db):
    proven, deleted = _addr("same"), _addr("same-del")
    u = _user(db, proven, joined="Nov 10, 2026")
    _user(db, deleted, joined="Nov 10, 2026")
    db.add(main.DeletedAccount(email=deleted, user_name="x",
                               deleted_at="2026-09-01T00:00:00", restored=False))
    db.commit()
    t1 = _trip(db, proven, "2026-11-10 18:00")
    t2 = _trip(db, deleted, "2026-11-10 18:00")
    _settle(db)
    assert (t1.user_id, t1.owner_state) == (u.id, "owned")
    assert t2.owner_state == "quarantined"
    assert _reviews(db, "saved_itineraries", t2.id)[0].reason == "unproven_same_day"


def test_an_undated_saved_place_follows_the_same_proof(db):
    proven, deleted = _addr("place"), _addr("place-del")
    u = _user(db, proven)
    _user(db, deleted)
    db.add(main.DeletedAccount(email=deleted, user_name="x",
                               deleted_at="2026-09-01T00:00:00", restored=False))
    s1 = main.SavedPlace(user_email=proven, place_id=901)
    s2 = main.SavedPlace(user_email=deleted, place_id=901)
    db.add_all([s1, s2])
    db.commit()
    _settle(db)
    assert (s1.user_id, s1.owner_state) == (u.id, "owned")
    assert s2.owner_state == "quarantined"
    assert _reviews(db, "saved_places", s2.id)[0].reason == "unproven_undated"


def test_a_restored_account_still_proves_single_holder(db):
    a = _addr("restored")
    u = _user(db, a)
    db.add(main.DeletedAccount(email=a, user_name="x",
                               deleted_at="2026-09-01T00:00:00", restored=True))
    s = main.SavedPlace(user_email=a, place_id=902)
    db.add(s)
    db.commit()
    _settle(db)
    assert (s.user_id, s.owner_state) == (u.id, "owned")


def test_anonymous_feedback_is_explicitly_unowned(db):
    f = main.AppFeedback(install_id="i", user_email=None, kind="bug", text="x",
                         app_version="1", platform="android",
                         created_at="2026-11-12T00:00:00")
    db.add(f)
    db.commit()
    _settle(db)
    assert (f.user_id, f.owner_state) == (None, "unowned")


def test_two_legacy_wallets_for_one_account_give_it_one(db):
    a = _addr("wallet")
    u = _user(db, a)
    w1 = main.UserCoin(user_email=a, coins=5, paid_levels=1)
    w2 = main.UserCoin(user_email=" " + a.upper(), coins=7, paid_levels=1)
    db.add_all([w1, w2])
    db.commit()
    _settle(db)
    assert (w1.user_id, w1.owner_state) == (u.id, "owned")
    assert (w2.user_id, w2.owner_state) == (None, "quarantined")
    assert _reviews(db, "user_coins", w2.id)[0].reason == "duplicate_owner"


def test_deletion_work_is_bound_only_to_a_deleted_holder(db):
    gone, back = _addr("gone"), _addr("back")
    g = _user(db, gone, status="Deleted")
    _user(db, back, status="Active")
    r1 = main.DeletedAccount(email=gone, user_name="x",
                             deleted_at="2026-11-01T00:00:00", restored=False)
    r2 = main.DeletedAccount(email=back, user_name="x",
                             deleted_at="2026-11-01T00:00:00", restored=False)
    r3 = main.DeletedAccount(email=_addr("nobody"), user_name="x",
                             deleted_at="2026-11-01T00:00:00", restored=False)
    db.add_all([r1, r2, r3])
    db.commit()
    _settle(db)
    assert r1.user_id == g.id
    assert r2.user_id is None and r3.user_id is None


def test_the_backfill_is_idempotent_and_reports_no_addresses(db):
    a = _addr("idem")
    _trip(db, a, "2026-11-12 09:30")               # no account: quarantined
    first = _settle(db)
    reviews = db.query(main.OwnershipReview).count()
    second = _settle(db)
    assert db.query(main.OwnershipReview).count() == reviews
    assert all(c["owned"] == 0 and not c["quarantined"]
               for c in second["tables"].values())
    assert "@" not in ao.summarise(first["tables"])


# The rules that depend on rename history, on the pure functions: an old-route
# rename row in the shared test database would change every other test's proof.

def test_a_rename_that_did_not_record_its_former_address_blocks_later_arrivals():
    h = ao.read_rename_history([("admin-new@x.io", None, None, "2026-10-01T10:00:00")])
    assert h.unrecorded == [("admin-new@x.io", date(2026, 10, 1))]
    # Someone who took an address on or after that day may have taken the freed one.
    assert not ao.single_holder_proven("a@x.io", date(2026, 10, 1), h, set())
    assert not ao.single_holder_proven("a@x.io", date(2026, 10, 5), h, set())
    # Someone who already held theirs before it could not have.
    assert ao.single_holder_proven("a@x.io", date(2026, 9, 30), h, set())
    # The renamed admin's own arrival does not count against them.
    assert ao.acquired_day("Sep 01, 2026", "admin-new@x.io", h) == date(2026, 10, 1)
    assert ao.single_holder_proven("admin-new@x.io", date(2026, 10, 1), h, set())


def test_a_recorded_former_address_is_never_proven():
    h = ao.read_rename_history([
        ("b@x.io", "b@x.io", "a@x.io -> b@x.io; every session signed out",
         "2026-11-20T10:00:00")])
    assert h.former == {"a@x.io"} and h.unrecorded == []
    assert not ao.single_holder_proven("a@x.io", date(2026, 11, 25), h, set())
    state, _h, reason = ao.decide(
        "a@x.io", None, False,
        [ao.Holder(9, "a@x.io", "Active", date(2026, 11, 25))], h, set())
    assert (state, reason) == ("quarantined", "unproven_undated")


def test_parse_day_reads_every_stored_shape():
    assert ao.parse_day("2026-11-20T10:00:00.123") == date(2026, 11, 20)
    assert ao.parse_day("2026-11-20 10:00") == date(2026, 11, 20)
    assert ao.parse_day("Nov 20, 2026") == date(2026, 11, 20)
    assert ao.parse_day("yesterday") is None and ao.parse_day(None) is None


# ── Credentials are bound to the account that earned them ───────────────────

import ast
import time

import jwt
from fastapi.testclient import TestClient

client = TestClient(main.app)


def _hand_over(db, old_holder, address, joined="Nov 20, 2026"):
    """`old_holder` leaves `address` (as a rename does) and a brand-new account
    takes it, both through the columns the real paths set."""
    old_holder.email = _addr("moved")
    old_holder.email_since = int(time.time())
    db.commit()
    new = _user(db, address, joined=joined)
    new.email_since = int(time.time())
    db.commit()
    main._TOKEN_VERSIONS.clear()
    return new


def test_every_minted_session_names_its_account():
    """A minting path that forgot uid/es would hand out a token the next holder
    of the address could not be told apart from."""
    tree = ast.parse(open(main.__file__, encoding="utf-8").read())
    calls = [n for n in ast.walk(tree) if isinstance(n, ast.Call)
             and getattr(n.func, "id", None) == "create_session_token"]
    assert len(calls) >= 8
    for call in calls:
        names = {k.arg for k in call.keywords}
        assert {"uid", "es"} <= names, f"create_session_token at line {call.lineno}"


def test_a_session_carries_uid_and_es_and_decodes_to_its_account(db):
    a = _addr("tok")
    u = _user(db, a)
    u.email_since = 1_700_000_000
    db.commit()
    main._TOKEN_VERSIONS.clear()
    token = main.create_session_token(a, 0, uid=u.id, es=u.email_since)
    claims = jwt.decode(token, main.JWT_SECRET_KEY, algorithms=[main.JWT_ALGORITHM])
    assert (claims["uid"], claims["es"]) == (u.id, 1_700_000_000)
    assert main.decode_session_account(token) == (a, u.id)


def test_the_previous_holders_token_is_refused_once_the_address_changes_hands(db):
    a = _addr("reuse")
    old = _user(db, a)
    bound = main.create_session_token(a, 0, uid=old.id, es=None)
    legacy = main.create_session_token(a, 0)      # no uid: minted before this build
    assert main.decode_session_token(bound) == a
    assert main.decode_session_token(legacy) == a

    _hand_over(db, old, a)

    # Same address, same token_version 0 -- and still not the same account.
    assert main.decode_session_token(bound) is None
    assert main.decode_session_token(legacy) is None
    for token in (bound, legacy):
        h = {"Authorization": f"Bearer {token}"}
        assert client.get(f"/api/app/users/{a}/itineraries", headers=h).status_code == 401
        assert client.post("/api/auth/refresh", headers=h).status_code == 401


def test_a_legacy_token_works_while_its_account_has_never_moved(db):
    a = _addr("legacy")
    u = _user(db, a)
    token = main.create_session_token(a, 0)
    assert main.decode_session_account(token) == (a, u.id)
    r = client.post("/api/auth/refresh", headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == 200
    renewed = jwt.decode(r.json()["token"], main.JWT_SECRET_KEY,
                         algorithms=[main.JWT_ALGORITHM])
    assert renewed["uid"] == u.id           # refresh moves it onto the account


def test_a_token_from_an_earlier_generation_of_the_account_is_refused(db):
    a = _addr("gen")
    u = _user(db, a)
    u.email_since = 1_700_000_000
    db.commit()
    main._TOKEN_VERSIONS.clear()
    stale = main.create_session_token(a, 0, uid=u.id, es=1_600_000_000)
    assert main.decode_session_token(stale) is None


def _ticket(email, iat):
    return jwt.encode({"sub": email, "typ": "signup", "provider": "google",
                       "name": "", "picture": "", "iat": iat,
                       "exp": int(time.time()) + 600},
                      main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)


def _complete(ticket):
    return client.post("/api/auth/signup/complete", json={
        "signup_ticket": ticket, "code": "000000", "first_name": "Ann",
        "last_name": "B", "dob": "1990-01-01", "gender": "female"})


def test_a_signup_ticket_older_than_the_address_holder_cannot_sign_into_it(db):
    a = _addr("ticket")
    old_ticket = _ticket(a, int(time.time()) - 600)
    u = _user(db, a)
    u.email_since = int(time.time()) - 60
    db.commit()
    assert _complete(old_ticket).status_code == 401
    assert _complete(_ticket(a, int(time.time()))).status_code == 200
    no_iat = jwt.encode({"sub": a, "typ": "signup", "exp": int(time.time()) + 600},
                        main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)
    assert _complete(no_iat).status_code == 401


def test_new_signup_tickets_carry_iat():
    claims = jwt.decode(main.create_signup_ticket("x@own.test", "google"),
                        main.JWT_SECRET_KEY, algorithms=[main.JWT_ALGORITHM])
    assert abs(claims["iat"] - time.time()) < 60


# ── Stages c/d: written with the owner, read by the owner ───────────────────

_OWNED_NAMES = ("SavedItinerary", "SavedPlace", "PlaceVisit", "VisitPhoto",
                "PlaceRating", "UserCoin", "GeneratedItinerary",
                "BehaviourEvent", "UserPreferenceProfile", "LoginEvent",
                "AppFeedback")


def test_no_owned_table_is_looked_up_by_address_any_more():
    """Reads, deletes and ownership checks go by user_id. The one exception is
    marked: the legacy coin migration reads rows from before any owner existed."""
    pattern = re.compile(r"\b(%s)\.user_email\s*(==|!=|\.in_\()" % "|".join(_OWNED_NAMES))
    src = open(main.__file__, encoding="utf-8").read().splitlines()
    offenders = [f"{i}: {line.strip()}" for i, line in enumerate(src, 1)
                 if pattern.search(line) and "legacy-address-read" not in line]
    assert not offenders, "\n".join(offenders)
    assert "require_self(request, rec.user_email)" not in "\n".join(src)


def _bearer(email, uid=None, es=None):
    return {"Authorization": "Bearer " + main.create_session_token(
        email, 0, uid=uid, es=es)}


def _save_trip(email, headers, name="Trip"):
    r = client.post(f"/api/app/users/{email}/itineraries",
                    json={"name": name, "payload": {}, "plan": {"days": []}},
                    headers=headers)
    assert r.status_code == 200, r.text
    return r.json()["id"]


def test_rows_follow_the_account_not_the_address(db):
    a, b = _addr("follow-a"), _addr("follow-b")
    u = _user(db, a)
    trip = _save_trip(a, _bearer(a, u.id))
    row = db.query(main.SavedItinerary).get(trip)
    assert (row.user_id, row.owner_state) == (u.id, "owned")

    # The account moves to b (no copy refresh: ownership must not need it).
    u.email, u.email_since = b, int(time.time())
    db.commit()
    main._TOKEN_VERSIONS.clear()
    mine = client.get(f"/api/app/users/{b}/itineraries",
                      headers=_bearer(b, u.id, u.email_since)).json()
    assert [t["id"] for t in mine["itineraries"]] == [trip]

    # A brand-new account at the old address sees nothing of it.
    n = _user(db, a)
    n.email_since = int(time.time())
    db.commit()
    theirs = client.get(f"/api/app/users/{a}/itineraries",
                        headers=_bearer(a, n.id, n.email_since)).json()
    assert theirs["itineraries"] == []
    # ...and cannot touch it by id either.
    h = _bearer(a, n.id, n.email_since)
    assert client.delete(f"/api/app/itineraries/{trip}", headers=h).status_code == 401
    assert client.put(f"/api/app/itineraries/{trip}/completed-days",
                      json={"completed_days": [0]}, headers=h).status_code == 401


def test_an_authenticated_write_with_no_account_is_refused(db):
    a = _addr("ghost")                     # a validly signed token, no account
    r = client.post(f"/api/app/users/{a}/itineraries",
                    json={"name": "x", "payload": {}, "plan": {}},
                    headers=_bearer(a))
    assert r.status_code == 401
    assert db.query(main.SavedItinerary).filter(
        main.SavedItinerary.user_email == a).count() == 0


def test_an_owner_check_never_matches_a_missing_id(db):
    from starlette.requests import Request

    def req(headers=()):
        return Request({"type": "http", "method": "GET", "path": "/x",
                        "headers": [(k.lower().encode(), v.encode())
                                    for k, v in headers], "query_string": b""})
    with pytest.raises(main.HTTPException):
        main.require_owner(req(), None)               # nobody asking, nobody owning
    a = _addr("nullrow")
    u = _user(db, a)
    signed = list(_bearer(a, u.id).items())
    with pytest.raises(main.HTTPException):
        main.require_owner(req(signed), None)         # a real caller, an unowned row
    assert main.require_owner(req(signed), u.id) == u.id
    with pytest.raises(main.HTTPException):
        main._owned(None)


def test_a_quarantined_row_is_invisible_to_whoever_holds_its_address(db):
    a = _addr("q")
    t = _trip(db, a, "2026-11-12 09:30")     # nobody holds a: quarantined
    _settle(db)
    u = _user(db, a)
    listed = client.get(f"/api/app/users/{a}/itineraries",
                        headers=_bearer(a, u.id)).json()["itineraries"]
    assert t.id not in [x["id"] for x in listed]


# ── Taking an address, and the work still attached to an old one ───────────

from datetime import datetime, timedelta


def test_a_clean_address_has_no_blockers(db):
    assert main._address_blockers(db, _addr("clean")) == []


def test_every_kind_of_leftover_blocks_taking_an_address(db):
    held, moved, owned, deleting, fenced = (_addr(t) for t in
                                            ("held", "moved", "owned", "del", "fence"))
    _user(db, held)
    db.add(main.ConnectNotification(user_email=moved, type="admin", payload="{}",
                                    created_at="2026-11-01T00:00:00"))
    db.add(main.SavedPlace(user_email=owned, place_id=77,
                           owner_state="quarantined"))
    db.add(main.DeletedAccount(email=deleting, user_name="x", restored=False,
                               deleted_at="2026-11-01T00:00:00"))
    db.add(main.AddressEvent(address=fenced, kind="released", at=time.time()))
    db.commit()
    assert main._address_blockers(db, held) == ["held"]
    assert main._address_blockers(db, moved) == ["moved_rows"]
    assert main._address_blockers(db, owned) == ["owned_rows"]
    assert main._address_blockers(db, deleting) == ["deletion_pending"]
    assert main._address_blockers(db, fenced) == ["recently_released"]


def test_a_new_account_cannot_take_an_address_with_leftovers(db):
    a = _addr("signup-held")
    db.add(main.SupportMessage(user_email=a, sender="user", text="hi",
                               created_at="2026-11-01T00:00:00"))
    db.commit()
    with pytest.raises(main.HTTPException) as err:
        main._create_oauth_user(db, a, "Ann", "B", "1990-01-01", "female")
    assert err.value.status_code == 409
    assert db.query(main.User).filter(main.User.email == a).count() == 0
    assert db.query(main.AuditLog).filter(
        main.AuditLog.action == "address_acquisition_held",
        main.AuditLog.target == a).count() == 1


def test_a_new_account_records_when_it_took_its_address(db):
    a = _addr("signup-ok")
    before = time.time()
    u = main._create_oauth_user(db, a, "Ann", "B", "1990-01-01", "female")
    assert u.email_since >= int(before)
    ev = db.query(main.AddressEvent).filter(main.AddressEvent.address == a).one()
    assert (ev.kind, ev.user_id) == ("acquired", u.id)


def test_deletion_work_runs_only_for_the_account_it_was_filed_for(db, monkeypatch):
    monkeypatch.setattr(main, "delete_upload", lambda *a, **k: None)
    a = _addr("purge")
    gone = _user(db, a, status="Deleted")
    rec = main.DeletedAccount(email=a, user_name="x", restored=False,
                              user_id=gone.id,
                              deleted_at=(datetime.now() - timedelta(days=40)).isoformat())
    db.add(rec)
    db.commit()
    # The address has since passed to somebody else.
    gone.email = _addr("purge-moved")
    db.commit()
    nxt = _user(db, a)
    keep = _trip(db, a, "2026-11-12 09:30")
    keep.user_id, keep.owner_state = nxt.id, "owned"
    db.commit()

    main.run_deletion_maintenance(db)
    db.expire_all()
    assert db.query(main.User).get(nxt.id) is not None
    assert db.query(main.SavedItinerary).get(keep.id) is not None
    assert rec.purged_at is None
    assert db.query(main.AuditLog).filter(
        main.AuditLog.action == "account_purge_held",
        main.AuditLog.target == a).count() >= 1


def test_a_purge_erases_the_accounts_rows_by_id_and_leaves_the_unowned(db, monkeypatch):
    monkeypatch.setattr(main, "delete_upload", lambda *a, **k: None)
    a = _addr("purge-own")
    u = _user(db, a, status="Deleted")
    mine = main.SavedPlace(user_email=a, place_id=88, user_id=u.id,
                           owner_state="owned")
    limbo = main.SavedPlace(user_email=a, place_id=89, owner_state="quarantined")
    db.add_all([mine, limbo])
    db.add(main.DeletedAccount(email=a, user_name="x", restored=False,
                               user_id=u.id,
                               deleted_at=(datetime.now() - timedelta(days=40)).isoformat()))
    db.commit()
    mine_id, limbo_id = mine.id, limbo.id
    main.run_deletion_maintenance(db)
    db.expire_all()
    assert db.query(main.SavedPlace).get(mine_id) is None
    assert db.query(main.SavedPlace).get(limbo_id) is not None   # for the owner to review


def test_soft_delete_files_the_work_against_the_account(db):
    a = _addr("soft")
    u = _user(db, a)
    main._soft_delete_account(db, u)
    rec = db.query(main.DeletedAccount).filter(main.DeletedAccount.email == a).one()
    assert rec.user_id == u.id


def test_a_write_naming_a_released_address_is_refused(db):
    a = _addr("released")
    db.add(main.AddressEvent(address=a, kind="released", user_id=None,
                             at=time.time() - 3600))
    db.commit()
    s = main.SessionLocal()
    try:
        s.add(main.ConnectNotification(user_email=a, type="match", payload="{}",
                                       created_at="2026-11-21T00:00:00"))
        with pytest.raises(main.HTTPException) as err:
            s.commit()
        assert err.value.status_code == 409
    finally:
        s.rollback()
        s.close()
    assert db.query(main.ConnectNotification).filter(
        main.ConnectNotification.user_email == a).count() == 0


def test_a_write_from_a_session_older_than_the_address_change_is_refused(db):
    a = _addr("moving")
    u = _user(db, a)
    s = main.SessionLocal()
    try:
        s.query(main.User).filter(main.User.id == u.id).first()   # session begins
        time.sleep(0.01)
        db.add(main.AddressEvent(address=a, kind="acquired", user_id=u.id,
                                 at=time.time()))
        db.commit()
        s.add(main.ConnectNotification(user_email=a, type="match", payload="{}",
                                       created_at="2026-11-21T00:00:00"))
        with pytest.raises(main.HTTPException):
            s.commit()
    finally:
        s.rollback()
        s.close()


def test_the_session_that_moved_an_address_may_write_under_it(db):
    a = _addr("own-event")
    s = main.SessionLocal()
    try:
        u = main._create_oauth_user(s, a, "Ann", "B", "1990-01-01", "female")
        s.add(main.ConnectNotification(user_email=a, type="admin", payload="{}",
                                       created_at="2026-11-21T00:00:00"))
        s.commit()
        assert u.id is not None
    finally:
        s.close()
