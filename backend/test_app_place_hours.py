"""The spot card's week of opening hours: GET /api/app/places/{id}/hours.

Admins can set per-day hours (place_hours) on top of a place's usual
opening/closing time. Until 2026-11-11 only the admin editor read them, so the
app showed one window for every day -- a place shut on Mondays said
"09:00 - 17:00" on Monday too. This route hands the app all seven days,
resolved by itinerary.hours.resolve_week, the same rule the planner uses:
a day's own row, else the usual hours, else "unlisted".

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_app_place_hours.db")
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

OWNER = "owner@example.com"
OTHER = "other@example.com"
MONDAY, TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY = range(7)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    db.query(main.PlaceHours).delete()
    db.query(main.Place).delete()
    db.commit()
    db.close()
    main.AccessGuardMiddleware._auth_hits.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    yield
    _wipe()


_next_lat = [55.90]


def _place(rows=(), status="approved", created_by=None, **fields):
    db = main.SessionLocal()
    _next_lat[0] += 0.01
    place = main.Place(place_name="Spot", latitude=_next_lat[0], longitude=-3.19,
                       status=status, created_by=created_by, **fields)
    db.add(place)
    db.commit()
    for weekday, opens, closes, closed in rows:
        db.add(main.PlaceHours(place_id=place.id, weekday=weekday,
                               opens=opens, closes=closes, closed=closed))
    db.commit()
    place_id = place.id
    db.close()
    return place_id


def _hours(place_id, email=None):
    if email:
        # A session for an account with no users row is refused at the token.
        db = main.SessionLocal()
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(user_name=email.split("@")[0], email=email,
                             role="User", status="Active"))
            db.commit()
        db.close()
    headers = ({"Authorization": f"Bearer {main.create_session_token(email)}"}
               if email else {})
    return client.get(f"/api/app/places/{place_id}/hours", headers=headers)


def test_the_week_has_seven_days_monday_first():
    r = _hours(_place(opening_time="09:00", closing_time="17:00"))
    assert r.status_code == 200, r.text
    days = r.json()["days"]
    assert [d["weekday"] for d in days] == list(range(7))
    assert all(d["kind"] == "open" and (d["opens"], d["closes"]) == ("09:00", "17:00")
               for d in days)


def test_a_closed_monday_shows_closed_and_a_blank_tuesday_shows_the_usual_hours():
    place_id = _place(
        rows=[(MONDAY, None, None, True),
              (TUESDAY, None, None, False),          # left blank in the editor
              (WEDNESDAY, "10:00", "14:00", False)],
        opening_time="09:00", closing_time="17:00")
    days = _hours(place_id).json()["days"]
    assert days[MONDAY]["kind"] == "closed"
    assert (days[TUESDAY]["kind"], days[TUESDAY]["opens"], days[TUESDAY]["closes"]) == \
        ("open", "09:00", "17:00")
    assert (days[WEDNESDAY]["opens"], days[WEDNESDAY]["closes"]) == ("10:00", "14:00")
    assert (days[THURSDAY]["opens"], days[THURSDAY]["closes"]) == ("09:00", "17:00")  # no row


def test_a_blank_day_with_no_usual_hours_is_unlisted_not_closed():
    days = _hours(_place(rows=[(MONDAY, "09:00", "17:00", False)])).json()["days"]
    assert {d["kind"] for d in days[1:]} == {"unlisted"}


def test_24_hours_and_an_overnight_window():
    assert {d["kind"] for d in _hours(_place(is_24_hours=True)).json()["days"]} == {"all_day"}
    days = _hours(_place(rows=[(FRIDAY, "22:00", "02:00", False)])).json()["days"]
    assert (days[FRIDAY]["opens"], days[FRIDAY]["closes"]) == ("22:00", "02:00")


def test_last_entry_is_passed_through():
    body = _hours(_place(opening_time="09:00", closing_time="17:00",
                         last_admission_minutes=45)).json()
    assert body["last_admission_minutes"] == 45


def test_a_pending_spot_is_visible_only_to_whoever_submitted_it():
    place_id = _place(status="pending", created_by=OWNER,
                      opening_time="09:00", closing_time="17:00")
    assert _hours(place_id, email=OWNER).status_code == 200
    assert _hours(place_id, email=OTHER).status_code == 404
    assert _hours(place_id).status_code == 404


def test_a_rejected_or_unknown_spot_is_a_404():
    assert _hours(_place(status="rejected", created_by=OWNER), email=OWNER).status_code == 404
    assert _hours(999999).status_code == 404
