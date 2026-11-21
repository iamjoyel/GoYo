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
