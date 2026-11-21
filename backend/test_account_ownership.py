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
