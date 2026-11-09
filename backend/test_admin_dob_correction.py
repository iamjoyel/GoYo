"""Support corrects a date of birth; the traveller cannot.

Since 2026-11-09 a stored date of birth is locked on the traveller's side (clearing it
let an under-18 account into Connect). A genuine mistake arrives in Help, and an admin
puts it right with PUT /api/admin/users/{id}/dob. The new date meets the sign-up rules,
the Connect card follows it, the change is audited, and the panel never sees a date it
was not given: the Users list stays free of birth dates (audit 2026-11-07, A2), and the
audit row says a correction was made without saying what either date was.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys
from datetime import date, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_dob_correction.db")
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

ADMIN = "boss@example.com"
TRAVELLER = "traveller@example.com"
OLD_DOB = "2011-02-03"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _years_ago(years):
    today = date.today()
    try:
        return today.replace(year=today.year - years).isoformat()
    except ValueError:                     # today is 29 February
        return today.replace(year=today.year - years, day=28).isoformat()


def _wipe():
    db = main.SessionLocal()
    db.query(main.ConnectProfile).delete()
    db.query(main.User).delete()
    db.query(main.AuditLog).filter(main.AuditLog.action == "user_dob_corrected").delete()
    db.commit()
    db.close()
    main.AccessGuardMiddleware._auth_hits.clear()
    main._TOKEN_VERSIONS.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    db = main.SessionLocal()
    db.add(main.User(user_name="boss_admin", email=ADMIN, password="x",
                     role="Admin", status="Active", joined="2026-01-01"))
    db.add(main.User(user_name="traveller", email=TRAVELLER, password="x",
                     role="User", status="Active", joined="2026-01-01", dob=OLD_DOB))
    db.commit()
    db.close()
    yield
    _wipe()


def _traveller():
    db = main.SessionLocal()
    try:
        return db.query(main.User).filter(main.User.email == TRAVELLER).one()
    finally:
        db.close()


def _admin_headers():
    return {"Authorization": f"Bearer {main.create_session_token(ADMIN, amr='otp')}"}


def _correct(dob, headers=None):
    return client.put(f"/api/admin/users/{_traveller().id}/dob", json={"dob": dob},
                      headers=_admin_headers() if headers is None else headers)


def test_an_admin_corrects_a_date_of_birth():
    r = _correct("1999-07-08")
    assert r.status_code == 200, r.text
    assert _traveller().dob == "1999-07-08"


def test_the_answer_carries_no_birth_date():
    r = _correct("1999-07-08")
    assert "1999-07-08" not in r.text and "dob" not in r.json()


def test_the_correction_moves_the_connect_card_too():
    db = main.SessionLocal()
    user = db.query(main.User).filter(main.User.email == TRAVELLER).one()
    db.add(main.ConnectProfile(user_id=user.id, user_email=TRAVELLER, display_name="T",
                               dob=OLD_DOB, age=15, gender="other",
                               created_at=main._now_str()))
    db.commit()
    db.close()
    assert _correct(_years_ago(30)).status_code == 200
    db = main.SessionLocal()
    try:
        card = (db.query(main.ConnectProfile)
                .filter(main.ConnectProfile.user_email == TRAVELLER).one())
        assert card.dob == _years_ago(30) and card.age == 30
    finally:
        db.close()


def test_the_sign_up_rules_still_apply():
    assert _correct(_years_ago(12)).status_code == 400
    assert _correct((date.today() + timedelta(days=2)).isoformat()).status_code == 400
    assert _correct("").status_code == 400
    assert _correct("not a date").status_code == 400
    assert _traveller().dob == OLD_DOB


def test_the_change_is_audited_without_either_date():
    assert _correct("1999-07-08").status_code == 200
    db = main.SessionLocal()
    try:
        row = (db.query(main.AuditLog)
               .filter(main.AuditLog.action == "user_dob_corrected").one())
        assert row.target == TRAVELLER
        text = f"{row.detail or ''}"
        assert "1999-07-08" not in text and OLD_DOB not in text
    finally:
        db.close()


def test_a_traveller_cannot_use_the_admin_route():
    own = {"Authorization": f"Bearer {main.create_session_token(TRAVELLER)}"}
    r = _correct("1990-01-01", headers=own)
    assert r.status_code in (401, 403), r.text
    assert _traveller().dob == OLD_DOB


def test_an_unknown_user_is_a_404():
    r = client.put("/api/admin/users/999999/dob", json={"dob": "1990-01-01"},
                   headers=_admin_headers())
    assert r.status_code == 404, r.text
