"""Every model column must exist on a database that predates it.

This file exists because of a real outage. `pref_interests` and `pref_dietary`
were added to the User model, the in-place column migrations ran only on
SQLite, and `create_all()` -- which creates missing TABLES but never missing
COLUMNS -- left the production Postgres without them. Every worker died on the
first query with "column users.pref_interests does not exist", and an entirely
additive change took the whole API down with a 502.

459 tests passed through that change, because every one of them ran against a
database built fresh from the current models. The gap is only visible when an
OLD database meets NEW code, which is exactly what a deploy is.
"""
import os

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_schema.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

from sqlalchemy import inspect, text

import main


def _columns(table):
    return {c["name"] for c in inspect(main.engine).get_columns(table)}


def test_every_model_column_exists_on_the_live_database():
    """The check the outage needed: what the models declare, against what the
    database actually has."""
    for model in (main.User, main.Place, main.Category, main.SavedItinerary,
                  main.BehaviourEvent, main.UserPreferenceProfile,
                  main.GeneratedItinerary, main.ItineraryItem):
        declared = {c.name for c in model.__table__.columns}
        actual = _columns(model.__tablename__)
        missing = declared - actual
        assert not missing, (
            f"{model.__tablename__} is missing {sorted(missing)} -- a database "
            f"created before those columns would 500 on every query")


def test_the_additive_column_list_covers_what_was_added_to_existing_tables():
    """Columns added to a table that already shipped need an entry in the
    additive list; new TABLES are handled by create_all and need none.

    Named explicitly rather than derived, so adding a column to `users` or
    `places` without registering it fails here rather than in production.
    """
    registered = {(t, c) for t, c, _s, _p in main._ADDITIVE_COLUMNS}

    for column in ("pref_interests", "pref_dietary"):
        assert ("users", column) in registered, (
            f"users.{column} was added to a table that already existed and is "
            f"not in _ADDITIVE_COLUMNS -- Postgres would never get it")
    for column in ("popularity_score", "hidden_gem_score", "tourist_level",
                   "avg_visit_minutes", "subcategory", "price_level"):
        assert ("places", column) in registered, (
            f"places.{column} is not in _ADDITIVE_COLUMNS")


def test_an_older_database_missing_a_column_is_repaired_on_boot():
    """Simulates the deploy: drop a column the way an older database would not
    have had it, then run the migration and confirm it comes back."""
    if not main._IS_SQLITE:
        return  # the DROP below is a SQLite-specific way to fake an old schema

    with main.engine.connect() as conn:
        conn.execute(text("ALTER TABLE users DROP COLUMN pref_dietary"))
        conn.commit()
    assert "pref_dietary" not in _columns("users")

    # What main.py does at import time, applied again.
    with main.engine.connect() as conn:
        for table, column, sqlite_type, _pg in main._ADDITIVE_COLUMNS:
            existing = [r[1] for r in conn.execute(text(f"PRAGMA table_info({table})"))]
            if column not in existing:
                conn.execute(text(
                    f"ALTER TABLE {table} ADD COLUMN {column} {sqlite_type}"))
        conn.commit()

    assert "pref_dietary" in _columns("users")
