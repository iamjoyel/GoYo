"""Field validation on the traveller card.

Found by hand on 2026-09-12: the phone number accepted "12345678901234567890".
The route never called validate_phone -- which every other phone entry point in
the app does -- so whatever was typed went to the database. Nothing else on the
card was length-capped either. The bio and the interest list were, which made
the caps read as deliberate when they were simply the two fields anyone had got
round to.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_connect_fields.db")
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

EMAIL = "cardowner@example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clear_limiters():
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    yield


@pytest.fixture(scope="module")
def token():
    # The public register route is gone (audit 2026-10-31, finding 2), so write
    # the row an admin-added account has.
    db = main.SessionLocal()
    try:
        if db.query(main.User).filter(main.User.email == EMAIL).first() is None:
            db.add(main.User(user_name="cardowner", email=EMAIL,
                             password=main.get_password_hash("hunter2pw"),
                             role="User", status="Active", joined="2026-01-01"))
            db.commit()
    finally:
        db.close()
    main.AccessGuardMiddleware._auth_hits.clear()
    res = client.post("/api/auth/login",
                      json={"email": EMAIL, "password": "hunter2pw"})
    assert res.status_code == 200, res.text
    return res.json()["token"]


def card(**overrides):
    """A valid traveller card, with the field under test overridden."""
    body = {
        "first_name": "Ada",
        "last_name": "Lovelace",
        "age": 30,
        "gender": "female",
        "bio": "Travelling the analytical engine circuit.",
        "interests": ["hiking"],
        "lat": 55.9486,
        "lon": -3.1999,
        "location_name": "Edinburgh, United Kingdom",
    }
    body.update(overrides)
    return body


def put(token, **overrides):
    return client.put(
        f"/api/connect/profile/{EMAIL}",
        headers={"Authorization": f"Bearer {token}"},
        json=card(**overrides),
    )


# -- the phone number, the one found by hand ---------------------------------

def test_a_valid_card_is_accepted(token):
    assert put(token, phone="+44 7700 900123").status_code == 200


def test_the_reported_bug_a_twenty_digit_phone_number(token):
    res = put(token, phone="12345678901234567890")
    assert res.status_code == 400, res.text
    assert "phone" in res.json()["detail"].lower()


def test_letters_are_not_a_phone_number(token):
    assert put(token, phone="call me maybe").status_code == 400


def test_a_phone_number_of_punctuation_is_refused(token):
    assert put(token, phone="+++---(((").status_code == 400


def test_too_short_is_refused(token):
    assert put(token, phone="12").status_code == 400


def test_an_absent_phone_number_is_fine_because_the_field_is_optional(token):
    assert put(token, phone=None).status_code == 200
    assert put(token, phone="").status_code == 200


def test_the_stored_number_is_the_validated_one(token):
    assert put(token, phone="  07700900123  ").status_code == 200
    db = main.SessionLocal()
    try:
        user = db.query(main.User).filter(main.User.email == EMAIL).first()
        assert user.phone_no == "07700900123", "the raw value was stored"
    finally:
        db.close()


# -- every other free-text field ---------------------------------------------

@pytest.mark.parametrize("field,cap", [
    ("first_name", main.CONNECT_NAME_MAX),
    ("last_name", main.CONNECT_NAME_MAX),
    ("job_title", main.CONNECT_SHORT_TEXT_MAX),
    ("work", main.CONNECT_SHORT_TEXT_MAX),
    ("education", main.CONNECT_SHORT_TEXT_MAX),
    ("ethnicity", main.CONNECT_SHORT_TEXT_MAX),
    ("diet", main.CONNECT_SHORT_TEXT_MAX),
    ("location_name", main.CONNECT_LOCATION_MAX),
])
def test_every_free_text_field_has_a_cap(token, field, cap):
    assert put(token, **{field: "x" * cap}).status_code == 200, \
        f"{field} refused a value exactly at its cap"
    over = put(token, **{field: "x" * (cap + 1)})
    assert over.status_code == 400, f"{field} accepted more than {cap}"
    assert "too long" in over.json()["detail"].lower()


def test_the_bio_cap_still_holds(token):
    assert put(token, bio="x" * main.CONNECT_BIO_MAX).status_code == 200
    assert put(token, bio="x" * (main.CONNECT_BIO_MAX + 1)).status_code == 400


def test_a_first_name_is_still_required(token):
    assert put(token, first_name="   ").status_code == 400


# -- languages got the treatment interests already had ------------------------

def test_languages_are_capped_in_number(token):
    many = [f"Lang{i}" for i in range(main.MAX_LANGUAGES + 3)]
    assert put(token, languages=many).status_code == 400


def test_a_language_is_capped_in_length(token):
    assert put(token, languages=["x" * 200]).status_code == 400


def test_duplicate_languages_are_folded_not_rejected(token):
    res = put(token, languages=["English", "english", "  English  "])
    assert res.status_code == 200
    db = main.SessionLocal()
    try:
        p = (db.query(main.ConnectProfile)
             .filter(main.ConnectProfile.user_email == EMAIL).first())
        assert p.languages == "English"
    finally:
        db.close()


# -- the client's numbers have to be the server's -----------------------------

def test_the_caps_match_the_flutter_constants():
    """flutter_app/lib/services/field_limits.dart mirrors these.

    If one side moves alone the client silently allows a value the server
    rejects, which is how the phone field got into this state.
    """
    assert main.CONNECT_NAME_MAX == 40
    assert main.CONNECT_SHORT_TEXT_MAX == 60
    assert main.CONNECT_BIO_MAX == 300
    assert main.MAX_INTERESTS == 8
    assert main.MAX_LANGUAGES == 8
