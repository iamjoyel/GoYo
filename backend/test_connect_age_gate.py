"""Connect stays 18+ now that GoYo accounts start at 13.

Until 2026-11-06 every account was 18+, so Connect could trust the birth date typed on
the traveller card. Once teenagers can sign up, that date is theirs to make up: a
15-year-old could type 1990 and be in Discover. The rule now reads the account's own
date of birth, the one sign-up checked, and refuses Connect to anyone under 18 with a
reason the app can switch on ("adults_only"). Offline Connect needs a traveller card
(`needs_card`), so it is held by the same line.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys
from datetime import date, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_connect_age_gate.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

TEEN = "teen@example.com"
ADULT = "adult@example.com"
NO_DOB = "older.account@example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _years_ago(years, extra_days=0):
    today = date.today()
    try:
        born = today.replace(year=today.year - years)
    except ValueError:                     # today is 29 February
        born = today.replace(year=today.year - years, day=28)
    return (born - timedelta(days=extra_days)).isoformat()


def _wipe():
    db = main.SessionLocal()
    db.query(main.ConnectProfile).delete()
    db.query(main.User).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    main.AccessGuardMiddleware._auth_hits.clear()


def _account(email, dob):
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=email.split("@")[0].replace(".", ""), email=email,
                         password="x", role="User", status="Active",
                         joined="2026-01-01", dob=dob))
        db.commit()
    finally:
        db.close()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    _account(TEEN, _years_ago(15))
    _account(ADULT, _years_ago(25))
    _account(NO_DOB, None)
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _auth(email):
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _card(**overrides):
    body = {"first_name": "Sam", "last_name": "Rivers", "age": 30,
            "gender": "female", "lat": 55.9486, "lon": -3.1999,
            "location_name": "Edinburgh, United Kingdom"}
    body.update(overrides)
    return body


def _put(email, **overrides):
    return client.put(f"/api/connect/profile/{email}", headers=_auth(email),
                      json=_card(**overrides))


def _has_card(email):
    db = main.SessionLocal()
    try:
        return (db.query(main.ConnectProfile)
                .filter(main.ConnectProfile.user_email == email).first()) is not None
    finally:
        db.close()


# -- a teenager's account ----------------------------------------------------------

def test_a_teenager_opening_connect_is_told_it_is_for_adults():
    r = client.get(f"/api/connect/profile/{TEEN}", headers=_auth(TEEN))
    assert r.status_code == 403, r.text
    assert r.json()["reason"] == "adults_only"
    assert "18" in r.json()["detail"]


def test_a_teenager_cannot_make_a_card_by_typing_an_adult_birth_date():
    r = _put(TEEN, dob="1990-01-01", age=36)
    assert r.status_code == 403, r.text
    assert r.json()["reason"] == "adults_only"
    assert not _has_card(TEEN)


def test_the_day_before_an_account_turns_18_is_still_refused():
    db = main.SessionLocal()
    user = db.query(main.User).filter(main.User.email == TEEN).one()
    user.dob = _years_ago(18, extra_days=-1)          # turns 18 tomorrow
    db.commit()
    db.close()
    assert _put(TEEN).status_code == 403


# -- adults, and accounts from before sign-up asked for a birth date --------------

def test_an_adult_account_makes_and_reads_its_card_as_before():
    assert _put(ADULT).status_code == 200
    r = client.get(f"/api/connect/profile/{ADULT}", headers=_auth(ADULT))
    assert r.status_code == 200, r.text


def test_an_adult_without_a_card_still_gets_the_404_that_opens_the_form():
    r = client.get(f"/api/connect/profile/{ADULT}", headers=_auth(ADULT))
    assert r.status_code == 404, r.text


def test_an_account_with_no_birth_date_falls_back_to_the_card_rule():
    assert _put(NO_DOB).status_code == 200
    r = _put(NO_DOB, age=16)
    assert r.status_code == 400, r.text


# -- Discover --------------------------------------------------------------------

def test_discover_never_shows_a_card_under_18_even_when_asked_to():
    assert _put(ADULT).status_code == 200
    db = main.SessionLocal()
    try:
        # A card that says 16: written straight to the table, as an account's
        # later change of birth date would leave it.
        young_user = main.User(user_name="young", email="young@example.com",
                               password="x", role="User", status="Active",
                               joined="2026-01-01", dob=_years_ago(16))
        older_user = main.User(user_name="older", email="older@example.com",
                               password="x", role="User", status="Active",
                               joined="2026-01-01", dob=_years_ago(30))
        db.add_all([young_user, older_user])
        db.commit()
        young = main.ConnectProfile(
            user_id=young_user.id, user_email="young@example.com",
            display_name="young", age=16, gender="female", home_lat=55.95,
            home_lon=-3.2, created_at=main._now_str())
        older = main.ConnectProfile(
            user_id=older_user.id, user_email="older@example.com",
            display_name="older", age=30, gender="female", home_lat=55.95,
            home_lon=-3.2, created_at=main._now_str())
        db.add_all([young, older])
        db.commit()
        young_id = main._public_id_for(db, young)
        older_id = main._public_id_for(db, older)
    finally:
        db.close()
    r = client.get("/api/connect/discover",
                   params={"email": ADULT, "min_age": 13}, headers=_auth(ADULT))
    assert r.status_code == 200, r.text
    assert older_id in r.text          # the query itself works
    assert young_id not in r.text


# -- every way into Connect, not just the card (review of this change) -------------
# An account that already holds a card and then changes its birth date to under 18
# (PUT /api/app/user also rewrites the card's age) must lose Connect as a whole: the
# card's existence is what every other route checks. Search never needed a card.

def _card_then_turn_young(email=ADULT):
    assert _put(email).status_code == 200
    db = main.SessionLocal()
    user = db.query(main.User).filter(main.User.email == email).one()
    user.dob = _years_ago(16)
    db.commit()
    db.close()


def test_search_is_closed_to_a_teenager_without_a_card():
    r = client.get("/api/connect/search", params={"email": TEEN, "q": "sam"},
                   headers=_auth(TEEN))
    assert r.status_code == 403, r.text


def test_search_never_returns_a_card_under_18():
    assert _put(NO_DOB).status_code == 200
    db = main.SessionLocal()
    try:
        young_user = main.User(user_name="youngsam", email="young.sam@example.com",
                               password="x", role="User", status="Active",
                               joined="2026-01-01", dob=_years_ago(16))
        db.add(young_user)
        db.commit()
        young = main.ConnectProfile(
            user_id=young_user.id, user_email="young.sam@example.com",
            display_name="youngsam", age=16, gender="female", home_lat=55.95,
            home_lon=-3.2, created_at=main._now_str())
        db.add(young)
        db.commit()
        young_id = main._public_id_for(db, young)
    finally:
        db.close()
    r = client.get("/api/connect/search", params={"email": NO_DOB, "q": "youngsam"},
                   headers=_auth(NO_DOB))
    assert r.status_code == 200, r.text
    assert young_id not in r.text


def test_a_card_holder_who_turns_young_loses_discover_matches_and_swipes():
    assert _put(NO_DOB).status_code == 200
    db = main.SessionLocal()
    try:
        target_id = main._public_id_for(db, main._get_profile_or_404(db, NO_DOB))
    finally:
        db.close()
    _card_then_turn_young()
    discover = client.get("/api/connect/discover", params={"email": ADULT},
                          headers=_auth(ADULT))
    assert discover.status_code == 403, discover.text
    matches = client.get(f"/api/connect/matches/{ADULT}", headers=_auth(ADULT))
    assert matches.status_code == 403, matches.text
    swipe = client.post("/api/connect/swipe", headers=_auth(ADULT),
                        json={"swiper_email": ADULT, "target_id": target_id,
                              "action": "like"})
    assert swipe.status_code == 403, swipe.text


def test_a_card_holder_who_turns_young_cannot_hold_an_offline_connect_key():
    _card_then_turn_young()
    db = main.SessionLocal()
    try:
        ok, why = main._nearby_eligible(db, ADULT)
    finally:
        db.close()
    assert not ok and why == "ineligible"


def test_reporting_a_card_still_works_whoever_it_belongs_to():
    # Safety tools look up the OTHER person's card: those lookups stay ungated,
    # so an adult can still report or block a card left behind by a young account.
    assert _put(NO_DOB).status_code == 200
    _card_then_turn_young()
    db = main.SessionLocal()
    try:
        young = (db.query(main.ConnectProfile)
                 .filter(main.ConnectProfile.user_email == ADULT).one())
        assert main._get_profile_or_404(db, ADULT).id == young.id
    finally:
        db.close()


def test_a_teenager_cannot_clear_their_birth_date_to_get_into_connect():
    # The reported bypass (2026-11-09): clear the account's date, then make a card
    # with an adult one. The clear is refused, so the card is too.
    clear = client.put(f"/api/app/user/{TEEN}", json={"dob": ""}, headers=_auth(TEEN))
    assert clear.status_code == 403, clear.text
    r = _put(TEEN, dob="1990-01-01", age=36)
    assert r.status_code == 403, r.text
    assert r.json()["reason"] == "adults_only"
    assert not _has_card(TEEN)


# -- the card save no longer writes the account's date ---------------------------
# Saving a card used to copy its typed date onto the account, and an empty one
# cleared it: a second way round "only support changes a date of birth".

def _account_dob(email):
    db = main.SessionLocal()
    try:
        return db.query(main.User).filter(main.User.email == email).one().dob
    finally:
        db.close()


def _card_row(email):
    db = main.SessionLocal()
    try:
        return (db.query(main.ConnectProfile)
                .filter(main.ConnectProfile.user_email == email).one())
    finally:
        db.close()


def test_a_card_with_another_date_leaves_the_account_date_and_follows_it():
    stored = _account_dob(ADULT)
    assert _put(ADULT, dob="1960-05-05", age=66).status_code == 200
    assert _account_dob(ADULT) == stored
    card = _card_row(ADULT)
    assert card.dob == stored and card.age == 25


def test_a_card_with_no_date_does_not_clear_the_account_date():
    stored = _account_dob(ADULT)
    assert _put(ADULT).status_code == 200
    assert _account_dob(ADULT) == stored


def test_an_account_with_no_date_still_takes_the_cards():
    assert _put(NO_DOB, dob="1985-03-03", age=41).status_code == 200
    assert _account_dob(NO_DOB) == "1985-03-03"


def test_a_stale_card_date_does_not_block_saving_an_adults_card():
    # The card's date is ignored once the account has one, so it is not checked
    # either: an old build's form holding a wrong date must still save.
    r = _put(ADULT, dob=_years_ago(16), age=16)
    assert r.status_code == 200, r.text
    assert _card_row(ADULT).dob == _account_dob(ADULT)
