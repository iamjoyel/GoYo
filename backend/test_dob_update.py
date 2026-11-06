"""A date of birth changed after sign-up meets the same rules as at sign-up.

Security audit 2026-10-31, finding 28. The age rule was enforced when an account was made
(and when a Connect profile is saved), but PUT /api/app/user/{email} took any valid date:
an account could be made and then say it was born last year. The update now applies the
same three checks as sign-up: not in the future, at least 13, and not over 120.

The minimum was 18 until 2026-11-06, when GoYo opened to anyone 13 or over. Connect
stays 18+, and test_connect_age_gate.py holds that line.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys
from datetime import date, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_dob_update.db")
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

EMAIL = "grown.up@example.com"
ORIGINAL_DOB = "1990-04-12"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    db.query(main.ConnectProfile).delete()
    db.query(main.User).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    main.AccessGuardMiddleware._auth_hits.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    db = main.SessionLocal()
    db.add(main.User(user_name="grownup", email=EMAIL, password="x", role="User",
                     status="Active", joined="2026-01-01", dob=ORIGINAL_DOB))
    db.commit()
    db.close()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _years_ago(years, extra_days=0):
    today = date.today()
    try:
        born = today.replace(year=today.year - years)
    except ValueError:                     # today is 29 February
        born = today.replace(year=today.year - years, day=28)
    return (born - timedelta(days=extra_days)).isoformat()


def _put(dob):
    token = main.create_session_token(EMAIL)
    return client.put(f"/api/app/user/{EMAIL}", json={"dob": dob},
                      headers={"Authorization": f"Bearer {token}"})


def _stored_dob():
    db = main.SessionLocal()
    try:
        return db.query(main.User).filter(main.User.email == EMAIL).one().dob
    finally:
        db.close()


def test_a_date_that_makes_the_account_under_13_is_refused_and_not_stored():
    r = _put(_years_ago(12))
    assert r.status_code == 400, r.text
    assert "at least 13" in r.text
    assert _stored_dob() == ORIGINAL_DOB


def test_a_child_born_last_year_is_refused():
    assert _put(_years_ago(1)).status_code == 400
    assert _stored_dob() == ORIGINAL_DOB


def test_the_day_someone_turns_13_is_accepted_and_the_day_before_is_not():
    just_13 = _years_ago(13)
    assert _put(just_13).status_code == 200
    assert _stored_dob() == just_13
    one_day_short = _years_ago(13, extra_days=-1)       # turns 13 tomorrow
    assert _put(one_day_short).status_code == 400
    assert _stored_dob() == just_13


def test_a_teenager_is_a_valid_account_age():
    assert _put(_years_ago(15)).status_code == 200
    assert _stored_dob() == _years_ago(15)


def test_a_date_in_the_future_is_refused():
    r = _put((date.today() + timedelta(days=3)).isoformat())
    assert r.status_code == 400, r.text
    assert "future" in r.text
    assert _stored_dob() == ORIGINAL_DOB


def test_an_age_over_120_is_refused():
    assert _put(_years_ago(130)).status_code == 400
    assert _stored_dob() == ORIGINAL_DOB


def test_something_that_is_not_a_date_is_still_refused():
    assert _put("last tuesday").status_code == 400
    assert _stored_dob() == ORIGINAL_DOB


def test_an_ordinary_adult_date_still_updates_the_account_and_the_connect_age():
    db = main.SessionLocal()
    user = db.query(main.User).filter(main.User.email == EMAIL).one()
    # User.connect_profile joins on user_id, not on the address.
    db.add(main.ConnectProfile(user_id=user.id, user_email=EMAIL, display_name="G",
                               age=30, gender="female", created_at=main._now_str()))
    db.commit()
    db.close()
    new_dob = _years_ago(40)
    assert _put(new_dob).status_code == 200
    assert _stored_dob() == new_dob
    db = main.SessionLocal()
    try:
        profile = (db.query(main.ConnectProfile)
                   .filter(main.ConnectProfile.user_email == EMAIL).one())
        assert profile.dob == new_dob and profile.age == 40
    finally:
        db.close()


def test_leaving_the_date_out_changes_nothing():
    token = main.create_session_token(EMAIL)
    r = client.put(f"/api/app/user/{EMAIL}", json={"first_name": "Gale"},
                   headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == 200
    assert _stored_dob() == ORIGINAL_DOB


# -- sign-up keeps the rule it always had ----------------------------------------
# The three checks moved into one helper that sign-up and the update now share, and no
# test reached sign-up before. The date is checked before the mailed code, so a wrong
# code is enough to see whether a date got through: 400 means refused on the date,
# 401 means the date passed and the code was the next thing looked at.

def _signup(dob):
    ticket = main.create_signup_ticket("new.person@example.com", "google")
    return client.post("/api/auth/signup/complete", json={
        "signup_ticket": ticket, "code": "000000", "first_name": "Sam",
        "last_name": "Rivers", "dob": dob, "gender": "female"})


def test_sign_up_turns_a_child_under_13_away():
    r = _signup(_years_ago(12))
    assert r.status_code == 400 and "You must be at least 13 to use GoYo" in r.text


def test_sign_up_lets_a_teenager_through_to_the_code_check():
    r = _signup(_years_ago(15))
    assert r.status_code == 401, r.text
    assert "Invalid or expired code" in r.text


def test_sign_up_still_refuses_a_future_date_and_an_age_over_120():
    future = _signup((date.today() + timedelta(days=3)).isoformat())
    assert future.status_code == 400 and "future" in future.text
    old = _signup(_years_ago(130))
    assert old.status_code == 400 and "valid date of birth" in old.text


def test_sign_up_lets_an_adult_date_through_to_the_code_check():
    r = _signup(_years_ago(30))
    assert r.status_code == 401, r.text
    assert "Invalid or expired code" in r.text
