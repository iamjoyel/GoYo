"""The learning loop end to end: an action becomes a signal becomes a profile.

The pure aggregation is specified in test_preferences.py. This covers the part
that touches the database — that using the app actually records something,
that the profile it feeds is readable, and above all that learning is a side
effect which can never break the thing the traveller was doing.
"""
import os

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_learning.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest
from fastapi.testclient import TestClient

import main
import preferences


@pytest.fixture()
def client():
    with TestClient(main.app) as c:
        yield c


@pytest.fixture()
def user(client):
    email = "learner@example.com"
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(email=email, user_name="learner"))
            db.commit()
        db.query(main.BehaviourEvent).filter(
            main.BehaviourEvent.user_email == email).delete()
        db.query(main.UserPreferenceProfile).filter(
            main.UserPreferenceProfile.user_email == email).delete()
        db.commit()
    finally:
        db.close()
    client.headers["authorization"] = f"Bearer {main.create_session_token(email)}"
    return email


def _events(email):
    db = main.SessionLocal()
    try:
        return (db.query(main.BehaviourEvent)
                  .filter(main.BehaviourEvent.user_email == email).all())
    finally:
        db.close()


# --------------------------------------------------------------------------
# recording
# --------------------------------------------------------------------------

def test_saving_a_trip_records_the_strong_positive_signal(client, user):
    res = client.post(
        f"/api/app/users/{user}/itineraries",
        json={"name": "Edinburgh", "payload": {"include_meals": True},
              "plan": {"days": [], "summary": {}}},
    )
    assert res.status_code == 200

    recorded = _events(user)
    assert [e.event_type for e in recorded] == ["itinerary_saved"]
    assert recorded[0].weight == preferences.SAVED_ITINERARY_WEIGHT


def test_a_guest_is_not_recorded_against_nobody(client):
    """A signed-out traveller has no profile to build, and a shared
    "anonymous" one would be worse than none."""
    db = main.SessionLocal()
    try:
        before = db.query(main.BehaviourEvent).count()
        main.record_behaviour(db, None, "itinerary_saved", weight=1.0,
                              dimensions={"museum": 1.0})
        assert db.query(main.BehaviourEvent).count() == before
    finally:
        db.close()


def test_recording_never_breaks_the_action_it_is_observing(client, user):
    """Learning is a side effect. If it fails, the save still succeeds."""
    db = main.SessionLocal()
    try:
        # A dimensions payload that cannot be serialised at all.
        main.record_behaviour(db, user, "itinerary_saved", weight=1.0,
                              dimensions={"bad": object()})
    finally:
        db.close()
    # The API is still alive and the next real save still works.
    assert client.post(
        f"/api/app/users/{user}/itineraries",
        json={"name": "After", "payload": {}, "plan": {"days": []}},
    ).status_code == 200


# --------------------------------------------------------------------------
# the profile
# --------------------------------------------------------------------------

def test_a_save_moves_the_stored_profile(client, user):
    db = main.SessionLocal()
    try:
        before = main.learned_profile(db, user)
        assert before.events_seen == 0

        main.record_behaviour(db, user, "itinerary_saved",
                              weight=preferences.SAVED_ITINERARY_WEIGHT,
                              dimensions={"Museum": 1.0})

        after = main.learned_profile(db, user)
        assert after.events_seen == 1
        assert after.scores["Museum"] > 0.5
    finally:
        db.close()


def test_an_unsaved_plan_is_recorded_but_teaches_nothing(client, user):
    db = main.SessionLocal()
    try:
        main.record_behaviour(db, user, "itinerary_generated",
                              weight=preferences.UNSAVED_ITINERARY_WEIGHT,
                              dimensions={"Museum": 1.0})

        assert len(_events(user)) == 1, "worth recording, so save rate stays measurable"
        assert main.learned_profile(db, user).events_seen == 0, "and worth nothing"
    finally:
        db.close()


def test_the_profile_endpoint_shows_learned_stated_and_the_blend(client, user):
    client.put(f"/api/app/user/{user}/travel-prefs", json={"interests": ["Castle"]})
    db = main.SessionLocal()
    try:
        main.record_behaviour(db, user, "itinerary_saved",
                              weight=preferences.SAVED_ITINERARY_WEIGHT,
                              dimensions={"Museum": 1.0})
    finally:
        db.close()

    body = client.get(f"/api/app/user/{user}/preference-profile").json()

    assert body["events_seen"] == 1
    assert body["scores"]["Museum"] > 0.5
    # A stated interest with no behaviour behind it still reaches the ranker.
    assert body["effective"]["Castle"] > 0.5
    assert 0.0 < body["confidence"] <= 1.0


def test_one_traveller_cannot_read_anothers_profile(client, user):
    assert client.get(
        "/api/app/user/someone-else@example.com/preference-profile"
    ).status_code == 401


# --------------------------------------------------------------------------
# deletion
# --------------------------------------------------------------------------

def test_deleting_an_account_takes_the_learning_with_it(client, user):
    db = main.SessionLocal()
    try:
        main.record_behaviour(db, user, "itinerary_saved",
                              weight=preferences.SAVED_ITINERARY_WEIGHT,
                              dimensions={"Museum": 1.0})
        assert _events(user)

        main.purge_personal_data(db, user, main._account_id(db, user))

        assert not _events(user)
        # The conclusion drawn about someone must not outlive the evidence.
        assert db.query(main.UserPreferenceProfile).filter(
            main.UserPreferenceProfile.user_email == user).count() == 0
    finally:
        db.close()
