"""Travel preferences: the interests and food choices a traveller states once.

Collected in the wizard and thrown away every time, so the same questions
came back on every trip. These are the standing answers -- a starting point
for each build, never a cage: the wizard's own chips stay editable per trip.

Mirrors test_place_hours_api.py's setup: main.py is imported against a
throwaway SQLite file so no real database is touched.
"""
import os

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_travel_prefs.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest
from fastapi.testclient import TestClient

import main


@pytest.fixture()
def client():
    with TestClient(main.app) as c:
        yield c


@pytest.fixture()
def user(client):
    email = "prefs-tester@example.com"
    db = main.SessionLocal()
    try:
        existing = db.query(main.User).filter(main.User.email == email).first()
        if existing is None:
            db.add(main.User(email=email, user_name="prefstester"))
            db.commit()
    finally:
        db.close()
    # These are owner-scoped routes, so OwnershipGuardMiddleware refuses them
    # without a session token for the same address -- a real token, not a
    # stub, so the guard is exercised rather than bypassed.
    client.headers["authorization"] = f"Bearer {main.create_session_token(email)}"
    return email


def test_a_traveller_who_has_stated_nothing_gets_empty_lists_not_an_error(client, user):
    res = client.get(f"/api/app/user/{user}/travel-prefs")
    assert res.status_code == 200
    assert res.json() == {"interests": [], "dietary": []}


def test_preferences_round_trip(client, user):
    res = client.put(
        f"/api/app/user/{user}/travel-prefs",
        json={"interests": ["Museum", "Mountain peak"], "dietary": ["Vegetarian"]},
    )
    assert res.status_code == 200
    assert res.json() == {
        "interests": ["Museum", "Mountain peak"],
        "dietary": ["Vegetarian"],
    }

    again = client.get(f"/api/app/user/{user}/travel-prefs")
    assert again.json()["interests"] == ["Museum", "Mountain peak"]
    assert again.json()["dietary"] == ["Vegetarian"]


def test_one_list_can_be_updated_without_clearing_the_other(client, user):
    client.put(
        f"/api/app/user/{user}/travel-prefs",
        json={"interests": ["Castle"], "dietary": ["Halal"]},
    )
    # Same partial-update convention as notification-prefs: an omitted field
    # means "leave it alone", not "empty it".
    client.put(f"/api/app/user/{user}/travel-prefs", json={"interests": ["Beach"]})

    body = client.get(f"/api/app/user/{user}/travel-prefs").json()
    assert body["interests"] == ["Beach"]
    assert body["dietary"] == ["Halal"]


def test_clearing_a_list_is_possible_and_distinct_from_omitting_it(client, user):
    client.put(
        f"/api/app/user/{user}/travel-prefs",
        json={"interests": ["Castle"], "dietary": ["Halal"]},
    )
    client.put(f"/api/app/user/{user}/travel-prefs", json={"dietary": []})

    body = client.get(f"/api/app/user/{user}/travel-prefs").json()
    assert body["interests"] == ["Castle"]
    assert body["dietary"] == []


def test_an_unknown_user_is_refused_not_a_silent_empty_profile(client):
    # A session for an account with no users row is refused at the token now
    # (401, test_session_fail_closed.py); it used to reach the route's 404.
    ghost = "nobody@example.com"
    client.headers["authorization"] = f"Bearer {main.create_session_token(ghost)}"
    assert client.get(f"/api/app/user/{ghost}/travel-prefs").status_code == 401
    assert client.put(
        f"/api/app/user/{ghost}/travel-prefs", json={"interests": []}
    ).status_code == 401


def test_one_traveller_cannot_read_or_write_another_persons_preferences(client, user):
    """Interests and food choices are personal data on an owner-scoped route.

    The `user` fixture holds a token for prefs-tester; naming someone else in
    the path must be refused rather than served.
    """
    other = "someone-else@example.com"
    assert client.get(f"/api/app/user/{other}/travel-prefs").status_code == 401
    assert client.put(
        f"/api/app/user/{other}/travel-prefs", json={"dietary": ["Vegan"]}
    ).status_code == 401
