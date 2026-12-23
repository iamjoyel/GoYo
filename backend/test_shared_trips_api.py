"""Sharing a trip into a chat or a group.

A copy made by social/shared_trip.py is stored and read back exactly as it was
made, whatever it is written in. What the tables refuse is in
test_groups_schema.py.

Sharing sends to all the chats asked for or to none: a chat that would refuse a
message refuses the trip in the same words, and then nothing is kept and nobody
is told. The people, groups and requests are made with the helpers of
test_groups_api.py.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import os
import random
import sys
import threading
import uuid
from concurrent.futures import ThreadPoolExecutor
from types import SimpleNamespace

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_shared_trips_api.db")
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
from social import shared_trip  # noqa: E402
from sqlalchemy import event  # noqa: E402
# Fixtures among them: pytest finds those by name in this module.
from test_groups_api import (  # noqa: E402,F401
    PG, _account, _answer, _block, _clean_up, _close, _fill, _friend, _headers,
    _idle_maintenance, _join, _keys, _leave, _made_by, _match, _pg_factory,
    _person, _queries, _remove, _restrict, _seal, _send, _send_invites, _sent,
    _set_member, _together, _until_blocking, client, pg_only)
from test_groups_notify import _of, told  # noqa: E402,F401

NOW = "2026-12-23 10:00:00"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _clean(session):
    """Trips, targets and one-to-one messages: test_groups_api.py's own cleaning
    does not know of them."""
    session.rollback()
    here = "%@groups.test"
    mine = [i for (i,) in session.query(main.User.id).filter(
        main.User.email.like(here))]
    trips = [i for (i,) in session.query(main.SharedTrip.id).filter(
        main.SharedTrip.owner_id.in_(mine))]
    for column, values in ((main.SharedTripTarget.shared_trip_id, trips),
                           (main.SharedTrip.id, trips)):
        session.query(column.class_).filter(column.in_(values)).delete(
            synchronize_session=False)
    session.query(main.ConnectMessage).filter(
        main.ConnectMessage.sender_email.like(here)).delete(
            synchronize_session=False)
    session.query(main.Place).filter(
        main.Place.created_by == "trips@groups.test").delete()
    session.commit()
    _clean_up(session)


@pytest.fixture
def db():
    """A session, and a database left as it was found: CI runs every file in one."""
    with main.SessionLocal() as session:
        yield session
        _clean(session)


@pytest.fixture(params=["sqlite", pytest.param("postgres", marks=pg_only)])
def anywhere(request, db, monkeypatch):
    """A session on either database, which the routes then use too."""
    if request.param == "sqlite":
        yield db
        return
    factory = request.getfixturevalue("PG")
    monkeypatch.setattr(main, "SessionLocal", factory)
    with factory() as session:
        yield session
        _clean(session)


def _user(db):
    name = uuid.uuid4().hex
    user = main.User(user_name=name, email=f"{name}@groups.test", role="User",
                     status="Active")
    db.add(user)
    db.flush()
    return user.id


def test_a_copy_is_read_back_as_it_was_made(db):
    plan = {"days": [{"date": "2027-05-01", "legs": [
        {"kind": "spot", "name": name, "place_id": i, "lat": 57.5, "lon": -6.2}
        for i, name in enumerate(("Sgùrr Alasdair", "എടക്കൽ ഗുഹ", "🏔️ Ridge"), 1)]}]}
    copy = shared_trip.build_copy(plan, None, include_stay=False)
    trip = main.SharedTrip(
        ref=uuid.uuid4().hex, client_id="one", owner_id=_user(db), title="Skye",
        start_date=copy.start_date, end_date=copy.end_date,
        days=len(copy.plan["days"]), cover_place_id=copy.place_ids[0],
        copy_json=copy.text, created_at=NOW)
    db.add(trip)
    db.commit()
    ref = trip.ref
    db.expunge_all()

    kept = db.query(main.SharedTrip).filter(main.SharedTrip.ref == ref).one()
    assert kept.copy_json == copy.text
    assert json.loads(kept.copy_json) == {"plan": copy.plan, "payload": None}
    assert (kept.start_date, kept.end_date, kept.days, kept.cover_place_id) == (
        "2027-05-01", "2027-05-01", 1, 1)
    # A trip need not say where it goes: the app may have no name for it.
    assert kept.destination is None


# ── Sharing: the trip and the chats ──────────────────────────────────────────

STAY = "The Balmoral, 1 Princes Street, Edinburgh"


def _plan(*names, theme="Old Town", ids=(), stay=STAY):
    """A trip of one day from a stay and back, with these spots in it."""
    here = {"kind": "stay", "name": stay, "lat": 55.9528, "lon": -3.1896,
            "arrival_hhmm": "09:07", "departure_hhmm": "09:07"}
    way = {"kind": "travel", "name": f"Travel to {stay}", "mode": "walking",
           "lat": 55.9528, "lon": -3.1896, "distance_km": 1.37,
           "duration_minutes": 17}
    spots = [{"kind": "spot", "name": name, "lat": 57.5 + n, "lon": -6.2,
              **({"place_id": ids[n]} if n < len(ids) else {})}
             for n, name in enumerate(names or ("Calton Hill",))]
    return {"days": [{"date": "2027-05-01", "theme": theme,
                      "legs": [here, way, *spots, way, here]}],
            "summary": {"travel_mode": "walking"}}


def _payload(**fields):
    return {"start_location": {"name": STAY, "lat": 55.9528, "lon": -3.1896},
            "start_date": "2027-05-01", "end_date": "2027-05-01",
            "diet": "vegan", **fields}


def _share(person, *targets, **fields):
    """The answer to this person sharing a trip to these chats."""
    body = {"client_id": uuid.uuid4().hex, "title": "Spring in Edinburgh",
            "destination": "Edinburgh", "plan": _plan(), "payload": _payload(),
            "include_stay": False, "targets": list(targets), **fields}
    # Written out, as a phone may send text that is not valid Unicode.
    return client.post("/api/connect/trips", content=json.dumps(body),
                       headers={**_headers(person),
                                "content-type": "application/json"})


def _shared(answer):
    assert answer.status_code == 200, answer.text
    assert "@" not in answer.text and "1990-04-17" not in answer.text
    return answer.json()


def _pair(db, a, name="Ben"):
    """(somebody `a` is connected with, the number of their chat)"""
    friend = _person(db, name)
    return friend, _match(db, a, friend)


def _chat_key(person, match_id):
    """The chat's key, as this person's phone gets it."""
    headers, path = _headers(person), "/api/connect"
    master = client.post(f"{path}/master-key", headers=headers,
                         json={"email": person.email})
    key = client.post(f"{path}/chat/{match_id}/key", headers=headers,
                      json={"email": person.email})
    assert (master.status_code, key.status_code) == (200, 200), key.text
    return key.json()["chat_key"]


def _to_chat(person, match_id, words="Shared a trip", **fields):
    """A one-to-one chat as a target, its text sealed as the app does it."""
    return {"match_id": match_id, "encrypted": True,
            "text": _seal(_chat_key(person, match_id), words), **fields}


def _to_group(person, group, words="Shared a trip", **fields):
    version, keys = _keys(person, group)
    return {"group_ref": group.ref, "encrypted": True, "key_version": version,
            "text": _seal(keys[str(version)], words), **fields}


def _say(person, target):
    """The same words sent to that chat as an ordinary message."""
    if target.get("match_id") is not None:
        return client.post(
            f"/api/connect/chat/{target['match_id']}/messages",
            headers=_headers(person),
            json={"sender_email": person.email, "text": target["text"],
                  "encrypted": target["encrypted"]})
    return _send(person, SimpleNamespace(ref=target["group_ref"]),
                 target["text"], target.get("key_version"),
                 encrypted=target["encrypted"])


def _rows(db):
    """How many rows there are of everything a share could leave behind."""
    db.rollback()
    return [db.query(table).count() for table in (
        main.SharedTrip, main.SharedTripTarget, main.ConnectMessage,
        main.ConnectGroupMessage, main.ConnectNotification)]


def _nothing(db, told, call):
    """The answer of `call`, which must leave nothing and tell nobody."""
    before = _rows(db)
    told.clear()
    answer = call()
    assert _rows(db) == before
    assert (told.live, told.pushes) == ([], [])
    return answer


def _place(db, status="approved"):
    place = main.Place(place_name=f"Spot {uuid.uuid4().hex[:6]}", status=status,
                       created_by="trips@groups.test",
                       # No two spots may be in one place.
                       latitude=random.uniform(-60, 60),
                       longitude=random.uniform(-170, 170))
    db.add(place)
    db.commit()
    return place.id


# ── Sharing: what is kept, answered and told ─────────────────────────────────

def test_share_reaches_every_chat_and_keeps_one_copy(anywhere, told):
    db = anywhere
    asha, cy = _person(db, "Ashalata"), None
    ben, chat = _pair(db, asha, "Benedikt")
    cy = _friend(db, asha, "Cyprian")
    group = _made_by(db, asha, cy)
    hidden, approved = _place(db, "pending"), _place(db)
    targets = [_to_group(asha, group), _to_chat(asha, chat)]
    client_id = uuid.uuid4().hex
    told.clear()
    before = _rows(db)
    answer = _shared(_share(
        asha, *targets, client_id=client_id,
        plan=_plan("Fairy Glen", "Calton Hill", ids=(hidden, approved))))

    assert [now - was for now, was in zip(_rows(db), before)] == [1, 2, 1, 1, 2]
    trip = db.query(main.SharedTrip).one()
    assert answer["trip"] == {
        "ref": trip.ref, "title": "Spring in Edinburgh",
        "destination": "Edinburgh", "start_date": "2027-05-01",
        "end_date": "2027-05-01", "days": 1}
    assert (trip.owner_id, trip.client_id, trip.cover_place_id) == (
        asha.id, client_id, approved)
    assert trip.copy_json == shared_trip.build_copy(
        _plan("Fairy Glen", "Calton Hill", ids=(hidden, approved)), _payload(),
        include_stay=False).text
    assert "vegan" not in trip.copy_json

    said = db.query(main.ConnectGroupMessage).filter_by(
        shared_trip_id=trip.id).one()
    line = db.query(main.ConnectMessage).filter_by(shared_trip_id=trip.id).one()
    assert (said.group_id, said.sender_id, said.kind, said.text, said.encrypted,
            said.key_version, said.client_id) == (
                group.id, asha.id, "text", targets[0]["text"], True, 1,
                client_id)
    assert (line.match_id, line.sender_email, line.text, line.encrypted) == (
        chat, asha.email, targets[1]["text"], True)
    assert [(t.match_id, t.group_id, t.message_id, t.revoked_at) for t in
            db.query(main.SharedTripTarget).order_by(
                main.SharedTripTarget.id)] == [
                    (None, group.id, said.id, None), (chat, None, line.id, None)]

    # Each message as that chat's own send route answers it, in the order asked.
    in_group, in_chat = answer["sent"]
    assert (in_group["match_id"], in_group["group_ref"]) == (None, group.ref)
    assert (in_chat["match_id"], in_chat["group_ref"]) == (chat, None)
    usual = _sent(_say(asha, targets[0]))
    assert in_group["message"] == {
        **usual, "id": said.id, "client_id": client_id,
        "created_at": said.created_at}
    usual = _sent(_say(asha, targets[1]))
    assert in_chat["message"] == {**usual, "id": line.id,
                                  "created_at": line.created_at}


def test_share_tells_each_chat_what_an_ordinary_message_tells_it(db, told):
    asha = _person(db)
    ben, chat = _pair(db, asha)
    cy = _friend(db, asha, "Cy")
    group = _made_by(db, asha, cy)
    targets = [_to_chat(asha, chat), _to_group(asha, group)]

    def heard(call):
        """All that was told, without the numbers, times and phone's ids."""
        db.query(main.ConnectNotification).delete()
        db.commit()
        main._GROUP_PUSHED.clear()
        told.clear()
        call()
        db.rollback()
        bells = sorted((n.user_email, n.type, n.payload)
                       for n in db.query(main.ConnectNotification))
        live = [(who, {**e, "message": {
            k: v for k, v in e["message"].items()
            if k not in ("id", "client_id", "created_at")}})
            for who, e in told.live]
        return bells, live, list(told.pushes)

    usual = heard(lambda: [_sent(_say(asha, t)) for t in targets])
    assert heard(lambda: _shared(_share(asha, *targets))) == usual
    assert len(usual[0]) == 2 and len(usual[1]) == 3 and len(usual[2]) == 2


def test_share_can_name_a_chat_in_words_that_are_not_sealed(db, told):
    """One-to-one only, where the ordinary route takes them too."""
    asha = _person(db)
    ben, chat = _pair(db, asha)
    answer = _shared(_share(asha, {"match_id": chat, "text": "  A trip  "}))
    assert answer["sent"][0]["message"]["text"] == "A trip"
    assert answer["sent"][0]["message"]["encrypted"] is False


def test_share_needs_no_destination_dates_or_cover(db, told):
    asha = _person(db)
    ben, chat = _pair(db, asha)
    plan = {"days": [{"legs": []}, {"legs": []}]}
    for destination in (None, "", " \u200b ", "x" * 81):
        trip = _shared(_share(asha, _to_chat(asha, chat), plan=plan, payload=None,
                              destination=destination))["trip"]
        assert {k: trip[k] for k in trip if k != "ref"} == {
            "title": "Spring in Edinburgh", "destination": None,
            "start_date": None, "end_date": None, "days": 2}
    assert {t.cover_place_id for t in db.query(main.SharedTrip)} == {None}


def test_share_cover_is_the_first_approved_spot(db, told):
    asha = _person(db)
    ben, chat = _pair(db, asha)
    rejected, first, second = (_place(db, "rejected"), _place(db), _place(db))
    for ids, cover in (((rejected, second, first), second),
                       ((first, second), first), ((rejected,), None),
                       ((2 ** 31 - 1,), None)):
        _shared(_share(asha, _to_chat(asha, chat),
                       plan=_plan("A", "B", "C", ids=ids)))
        db.rollback()
        assert db.query(main.SharedTrip).order_by(
            main.SharedTrip.id.desc()).first().cover_place_id == cover


# ── Sharing: refused, with nothing left behind ───────────────────────────────

def _refused_as_a_message_is(db, told, person, bad, good, status):
    """Alone, before a good chat and after one: always the answer that chat
    gives to the same words sent as a message."""
    usual = _nothing(db, told, lambda: _say(person, bad))
    assert usual.status_code == status, usual.text
    for targets in ([bad], [bad, good], [good, bad]):
        answer = _nothing(db, told, lambda: _share(person, *targets))
        assert (answer.status_code, answer.json()) == (status, usual.json())


@pytest.mark.parametrize("why, status", [
    ("not theirs", 403), ("no such chat", 404), ("blocked them", 403),
    ("blocked by them", 403), ("empty", 400), ("too long", 400),
    ("rude", 400)])
def test_share_is_refused_as_a_message_to_that_chat_is(anywhere, told, why,
                                                       status):
    db = anywhere
    asha, dee = _person(db), _person(db, "Dee")
    ben, chat = _pair(db, asha)
    good = _to_chat(asha, _pair(db, asha, "Cy")[1])
    bad = _to_chat(asha, chat)
    if why == "not theirs":
        bad = {**bad, "match_id": _match(db, ben, dee)}
    elif why == "no such chat":
        bad = {**bad, "match_id": 2 ** 31 - 1}
    elif why == "blocked them":
        _block(db, asha, ben)
    elif why == "blocked by them":
        _block(db, ben, asha)
    elif why == "empty":
        bad = {**bad, "text": "  "}
    elif why == "too long":
        bad = {**bad, "text": "x" * 2001}
    else:
        bad = _to_chat(asha, chat, "what a sh1t trip")
    _refused_as_a_message_is(db, told, asha, bad, good, status)


@pytest.mark.parametrize("why, status", [
    ("never in it", 404), ("invited", 404), ("left", 404), ("removed", 404),
    ("closed", 404), ("no such group", 404), ("old key", 409),
    ("no version", 409), ("not sealed", 400), ("another key", 400),
    ("rude", 400), ("hidden rude", 400), ("empty", 400)])
def test_share_is_refused_as_a_message_to_that_group_is(anywhere, told, why,
                                                        status):
    db = anywhere
    zeb = _person(db, "Zeb")
    asha = _friend(db, zeb, "Asha")
    good = _to_chat(asha, _pair(db, asha, "Cy")[1])
    group = _made_by(db, zeb, asha)
    bad = _to_group(asha, group)
    if why in ("never in it", "invited"):
        other = _made_by(db, zeb)
        bad = {**bad, "group_ref": other.ref}
        if why == "invited":
            assert _send_invites(zeb, other, [asha]).status_code == 200
    elif why == "left":
        assert _leave(asha, group).status_code == 200
    elif why == "removed":
        assert _remove(zeb, group, asha).status_code == 200
    elif why == "closed":
        assert _close(zeb, group).status_code == 200
    elif why == "no such group":
        bad = {**bad, "group_ref": uuid.uuid4().hex}
    elif why == "old key":
        cy = _friend(db, zeb, "Cyril")
        assert _send_invites(zeb, group, [cy]).status_code == 200
        assert _answer(cy, group, "accept").status_code == 200
        assert _leave(cy, group).status_code == 200
    elif why == "no version":
        bad = {**bad, "key_version": None}
    elif why == "not sealed":
        bad = {**bad, "text": "Shared a trip", "encrypted": False}
    elif why == "another key":
        bad = {**bad, "text": _seal(main.key_service.b64(os.urandom(32)), "hi")}
    elif why == "rude":
        bad = _to_group(asha, group, "what a shit trip")
    elif why == "hidden rude":
        bad = _to_group(asha, group, "what a sh\u3164it trip")
    else:
        bad = _to_group(asha, group, "   ")
    _refused_as_a_message_is(db, told, asha, bad, good, status)


@pytest.mark.parametrize("target", [
    {"match_id": 2 ** 70}, {"match_id": 0}, {"match_id": -1},
    {"group_ref": "\ud800"}, {"group_ref": ""}, {"group_ref": "caf\u00e9"}])
def test_share_with_a_chat_nobody_could_have_is_not_found(anywhere, told, target):
    asha = _person(anywhere)
    answer = _nothing(anywhere, told, lambda: _share(asha, {
        "text": "A trip", **target}))
    assert (answer.status_code, answer.json()["detail"]) == (
        404, "Match not found" if "match_id" in target else "Group not found")


def test_share_is_for_adults_with_a_card_in_good_standing(db, told):
    def refused(person, *status):
        answer = _nothing(db, told, lambda: _share(person, target))
        assert answer.status_code in status, answer.text
        return answer.json()["detail"]

    def sharer(**account):
        nonlocal target
        person = _person(db, **account)
        target = {"match_id": _pair(db, person)[1], "text": "A trip"}
        return person

    target = None
    assert refused(sharer(dob="2015-01-01"), 403) == main.CONNECT_ADULTS_ONLY
    refused(sharer(card=False), 404)
    limited = sharer()
    _restrict(db, limited)
    assert refused(limited, 403) == main._RESTRICTED_COPY
    db.query(main.ModerationAction).update({"kind": "suspended"})
    db.commit()
    assert refused(limited, 403) == main._RESTRICTED_COPY
    for status in ("Suspended", "Deleted"):
        person = sharer()
        asked = _headers(person)
        _account(db, person, status)
        answer = _nothing(db, told, lambda: client.post(
            "/api/connect/trips", headers=asked, json={
                "client_id": "12345678", "title": "T", "plan": _plan(),
                "targets": [target]}))
        assert answer.status_code == 401, answer.text
    assert _nothing(db, told, lambda: client.post(
        "/api/connect/trips", json={})).status_code == 401


def test_share_sends_to_one_to_ten_chats_each_named_once(db, told):
    asha = _person(db)
    ben, chat = _pair(db, asha)
    group = _made_by(db, asha, ben)
    a, b = _to_chat(asha, chat), _to_group(asha, group)
    for targets, words in (
            ([], "Choose between 1 and 10 chats."),
            ([a] * 11, "Choose between 1 and 10 chats."),
            ([{"text": "A trip"}], "Choose a chat or a group."),
            ([{**a, "group_ref": group.ref}], "Choose a chat or a group."),
            ([a, b, a], "Choose each chat only once."),
            ([b, a, b], "Choose each chat only once."),
            # The same group, however it is written.
            ([b, {**b, "group_ref": f" {group.ref} "}],
             "Choose each chat only once.")):
        answer = _nothing(db, told, lambda: _share(asha, *targets))
        assert (answer.status_code, answer.json()) == (400, {"detail": words})


def test_share_needs_the_phones_own_id_for_it(db, told):
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    for client_id in (None, "", "short", "x" * 65, "has a space", "caf\u00e9cafe"):
        answer = _nothing(db, told, lambda: _share(asha, target,
                                                   client_id=client_id))
        assert (answer.status_code, answer.json()) == (
            400, {"detail": "Invalid request key"})


def test_share_title_is_cleaned_and_required(db, told):
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    for title in ("", "   ", "\u200b\u3164", "x" * 81, "x" * 100_000):
        answer = _nothing(db, told, lambda: _share(asha, target, title=title))
        assert (answer.status_code, answer.json()) == (
            400, {"detail": "Give the trip a title of up to 80 characters."})
    for typed, kept in (("  Skye\n in\tMay ", "Skye in May"), ("x" * 80,) * 2,
                        ("Skye\u202e yaM", "Skye yaM"),
                        ("GoYo Support", "GoYo Support"),
                        ("\u0d0e\u0d1f\u0d15\u0d4d\u0d15\u0d7d",) * 2):
        assert _shared(_share(asha, target, title=typed))["trip"]["title"] == kept


@pytest.mark.parametrize("fields", [
    {"title": "A SECRETWORD sh1t trip"},
    {"title": "A SECRETWORD sh\u200bit trip"},
    {"title": "A SECRETWORD sh\u3164it trip"}])
def test_share_refuses_a_rude_title_without_repeating_it(db, told, fields):
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    answer = _nothing(db, told, lambda: _share(asha, target, **fields))
    assert answer.status_code == 400
    assert "inappropriate language" in answer.json()["detail"]
    assert "SECRETWORD" not in answer.text and "sh" not in answer.text.lower()


def test_share_leaves_out_a_place_name_that_reads_as_rude(db, told):
    """There is a Dickens Museum, and the phone fills these in by itself. So
    the name goes and the trip does not."""
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    plan = _plan("Dickens Museum", "sh\u3164it creek", "Calton Hill",
                 theme="shit day", ids=(7,))
    area = {"osm_type": "relation", "osm_id": 1, "bbox": [55.8, 56.0, -3.4, -3.0]}
    trip = _shared(_share(asha, target, plan=plan, destination="Shit Creek",
                          payload=_payload(area={"name": "Shit Creek", **area}))
                   )["trip"]
    assert trip["destination"] is None
    row = db.query(main.SharedTrip).filter_by(ref=trip["ref"]).one()
    kept = json.loads(row.copy_json)
    assert kept["payload"] is None and "theme" not in kept["plan"]["days"][0]
    # The first can still be named from its own row when the trip is opened.
    spots = [leg for leg in kept["plan"]["days"][0]["legs"]
             if leg["kind"] == "spot"]
    assert [(leg.get("place_id"), leg.get("name")) for leg in spots] == [
        (7, None), (None, None), (None, "Calton Hill")]
    for word in ("Dickens", "creek", "Creek", "shit"):
        assert word not in row.copy_json
    trip = _shared(_share(asha, target, payload=_payload(
        area={"name": "Edinburgh", **area})))["trip"]
    row = db.query(main.SharedTrip).filter_by(ref=trip["ref"]).one()
    assert json.loads(row.copy_json)["payload"]["area"]["name"] == "Edinburgh"


def test_share_does_not_make_one_word_of_two_names(db, told):
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    _shared(_share(asha, target, plan=_plan("Porthcawl sh", "it")))


@pytest.mark.parametrize("fields, words", [
    ({"plan": None}, "This trip has no days to share."),
    ({"plan": {"days": [{"legs": []}] * 31}},
     "A shared trip can have up to 30 days."),
    ({"plan": {"days": [{"legs": [{"kind": "hotel"}]}]}},
     "Part of this trip cannot be read."),
    ({"payload": ["x"]}, "The request behind this trip cannot be read.")])
def test_share_of_what_is_no_trip_says_why(db, told, fields, words):
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    answer = _nothing(db, told, lambda: _share(asha, target, **fields))
    assert (answer.status_code, answer.json()) == (400, {"detail": words})


def test_share_too_large_is_refused_before_it_is_looked_at(db, told, monkeypatch):
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    monkeypatch.setattr(shared_trip, "build_copy",
                        lambda *a, **k: pytest.fail("it was worked on"))
    answer = _nothing(db, told, lambda: _share(
        asha, target, plan={"days": [], "x": "x" * main.MAX_JSON_BODY_BYTES}))
    assert answer.status_code == 413
    # What reads as JSON under another name is held to nine megabytes only.
    body = {"client_id": "12345678", "title": "T", "plan": _plan(),
            "targets": [target]}
    for kind in ("application/vnd.goyo+json", "Application/JSON"):
        answer = _nothing(db, told, lambda: client.post(
            "/api/connect/trips", content=json.dumps(body),
            headers={**_headers(asha), "content-type": kind}))
        assert answer.status_code == 415, answer.text


def test_share_has_an_allowance_of_its_own(db, told, monkeypatch):
    monkeypatch.setattr(main, "_TRIP_SHARES_PER_HOUR", 2)
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    first = uuid.uuid4().hex
    _shared(_share(asha, target, client_id=first))
    for _ in range(3):                               # a retry counts for nothing
        _shared(_share(asha, target, client_id=first))
    assert _share(asha, target, title="").status_code == 400
    monkeypatch.setattr(shared_trip, "build_copy",
                        lambda *a, **k: pytest.fail("it was worked on"))
    answer = _nothing(db, told, lambda: _share(asha, target))
    assert answer.status_code == 429
    assert answer.headers["retry-after"] == "3600"
    _shared(_share(asha, target, client_id=first))


def test_share_to_groups_counts_as_a_message_to_each(db, told, monkeypatch):
    monkeypatch.setattr(main.social_groups, "MESSAGES_PER_MINUTE", 3)
    asha = _person(db)
    groups = [_made_by(db, asha) for _ in range(2)]
    targets = [_to_group(asha, g) for g in groups]
    _shared(_share(asha, *targets))
    _sent(_say(asha, targets[0]))
    usual = _say(asha, targets[0])
    answer = _nothing(db, told, lambda: _share(asha, *targets))
    assert usual.status_code == answer.status_code == 429
    assert usual.json() == answer.json()


# ── Sharing: a stay that is hidden ───────────────────────────────────────────

def test_share_never_says_where_they_stay_unless_asked_to(db, told):
    asha = _person(db)
    ben, chat = _pair(db, asha)
    group = _made_by(db, asha, ben)
    targets = [_to_chat(asha, chat), _to_group(asha, group)]
    told.clear()

    def everything(**fields):
        """All that is kept, answered and sent, as one text."""
        answer = _share(asha, *targets, **fields)
        _shared(answer)
        db.rollback()
        kept = [str({c.name: getattr(row, c.name) for c in row.__table__.columns})
                for table in (main.SharedTrip, main.SharedTripTarget,
                              main.ConnectMessage, main.ConnectGroupMessage,
                              main.ConnectNotification)
                for row in db.query(table)]
        return "\n".join([answer.text, *kept, json.dumps(told.live),
                          json.dumps(told.pushes)])

    for hide in (False, None, "true", "false", 1, "yes"):
        said = everything(include_stay=hide, destination=STAY)
        for secret in ("Balmoral", "Princes", "55.95", "3.189", "1.37", "09:07"):
            assert secret not in said, (hide, secret)
    assert {t.destination for t in db.query(main.SharedTrip)} == {None}

    for title in ("Trip \u00b7 The Balmoral", "Trip - the b\u200balmoral",
                  "Trip \u00b7 " + STAY):
        answer = _nothing(db, told, lambda: _share(asha, *targets, title=title))
        assert (answer.status_code, answer.json()) == (400, {"detail": (
            "The title says where you're staying. Choose another title, or "
            "include the stay.")})

    said = everything(include_stay=True, title="Trip \u00b7 The Balmoral",
                      destination=STAY)
    assert "Princes" in said and "55.9528" in said and "1.37" in said


# ── Sharing: again, and at once ──────────────────────────────────────────────

def test_share_again_answers_the_same_and_adds_nothing(anywhere, told):
    db = anywhere
    asha = _person(db)
    ben, chat = _pair(db, asha)
    group = _made_by(db, asha, ben)
    targets = [_to_group(asha, group), _to_chat(asha, chat)]
    client_id = uuid.uuid4().hex
    first = _share(asha, *targets, client_id=client_id)
    _shared(first)
    for other in ({}, {"title": "Another", "plan": None}, {"targets": []},
                  {"title": "", "targets": targets * 9, "include_stay": True}):
        again = _nothing(db, told, lambda: _share(asha, *targets, **{
            "client_id": client_id, **other}))
        assert (again.status_code, again.content) == (200, first.content)
    # It is the phone's own number: somebody else's share is another.
    theirs = _shared(_share(ben, _to_chat(ben, chat), client_id=client_id))
    assert theirs["trip"]["ref"] != first.json()["trip"]["ref"]


def test_share_again_shows_nothing_of_a_chat_that_has_closed(anywhere, told):
    db = anywhere
    zeb = _person(db, "Zeb")
    asha = _friend(db, zeb, "Asha")
    ben, chat = _pair(db, asha)
    group = _made_by(db, zeb, asha)
    client_id = uuid.uuid4().hex
    targets = [_to_chat(asha, chat), _to_group(asha, group)]
    first = _shared(_share(asha, *targets, client_id=client_id))
    _block(db, ben, asha)
    assert _remove(zeb, group, asha).status_code == 200
    again = _nothing(db, told, lambda: _share(asha, client_id=client_id))
    assert _shared(again) == {**first, "sent": [
        {**entry, "message": None} for entry in first["sent"]]}


def test_share_that_loses_a_race_with_its_own_retry_returns_that_share(
        db, told, monkeypatch):
    """SQLite has no row lock, so there the unique rule settles it."""
    asha = _person(db)
    ben, chat = _pair(db, asha)
    group = _made_by(db, asha, ben)
    targets = [_to_chat(asha, chat), _to_group(asha, group)]
    client_id = uuid.uuid4().hex
    look, winner = main._lock_groups, []

    def overtaken(*args):
        # Past every look for an earlier try.
        monkeypatch.setattr(main, "_lock_groups", look)
        winner.append(_share(asha, *targets, client_id=client_id))
        return look(*args)

    monkeypatch.setattr(main, "_lock_groups", overtaken)
    before = _rows(db)
    told.clear()
    loser = _share(asha, *targets, client_id=client_id)
    _shared(winner[0])
    assert (loser.status_code, loser.content) == (200, winner[0].content)
    assert [now - was for now, was in zip(_rows(db), before)] == [1, 2, 1, 1, 2]
    assert len(told.heard("message")) == 1


def test_share_with_the_id_of_a_message_already_sent_leaves_nothing(db, told):
    asha = _person(db)
    group = _made_by(db, asha)
    client_id = uuid.uuid4().hex
    target = _to_group(asha, group)
    _sent(_send(asha, group, target["text"], client_id=client_id))
    answer = _nothing(db, told, lambda: _share(asha, target,
                                               client_id=client_id))
    assert (answer.status_code, answer.json()) == (
        409, {"detail": "Please try again."})


@pg_only
def test_share_twice_at_once_sends_once(PG, told, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben, chat = _pair(db, asha)
        group = _made_by(db, asha, ben)
        targets = [_to_chat(asha, chat), _to_group(asha, group)]
        client_id, before = uuid.uuid4().hex, _rows(db)
        told.clear()
        answers = _together(monkeypatch, *[
            lambda: _share(asha, *targets, client_id=client_id)] * 2,
            at="_trip_copy")
        assert [a.status_code for a in answers] == [200, 200], answers
        assert answers[0].content == answers[1].content
        assert [now - was for now, was in zip(_rows(db), before)] == [
            1, 2, 1, 1, 2]
        assert told.heard("message") == _of(ben)
        assert told.heard("group_message") == _of(asha, ben)
        _clean(db)


@pg_only
def test_share_by_two_people_into_the_same_chats_both_go_through(
        PG, told, monkeypatch):
    """Named in opposite orders: locked in that order, each could hold what the
    other waits for until one is killed."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben, chat = _pair(db, asha)
        groups = [_made_by(db, asha, ben) for _ in range(4)]

        def of(person, order):
            return [_to_group(person, g) for g in order] + [
                _to_chat(person, chat)]

        mine, theirs = of(asha, groups), of(ben, groups[::-1])[::-1]
        for _ in range(3):
            answers = _together(monkeypatch, lambda: _share(asha, *mine),
                                lambda: _share(ben, *theirs), at="_trip_copy")
            assert [a.status_code for a in answers] == [200, 200], answers
        _clean(db)


# ── Sharing: what changes while the copy is made ─────────────────────────────

@pytest.mark.parametrize("change", [
    "blocked", "blocked by them", "match gone", "left", "new key", "restricted",
    "deleted"])
def test_share_asks_again_after_the_copy_is_made(anywhere, told, monkeypatch,
                                                 change):
    db = anywhere
    zeb = _person(db, "Zeb")
    asha = _friend(db, zeb, "Asha")
    ben, chat = _pair(db, asha)
    cy = _friend(db, zeb, "Cy")
    group = _made_by(db, zeb, asha, cy)
    target = _to_chat(asha, chat)
    targets = [target, _to_group(asha, group)]
    make, seen = main._trip_copy, []

    def meanwhile(data):
        copy = make(data)
        if change == "blocked":
            _block(db, asha, ben)
        elif change == "blocked by them":
            assert client.post("/api/connect/block", headers=_headers(ben), json={
                "blocker_email": ben.email, "blocked_id": asha.handle
                }).status_code == 200
        elif change == "match gone":
            main.purge_personal_data(db, ben.email, ben.id)
        elif change == "left":
            assert _leave(asha, group).status_code == 200
        elif change == "new key":
            assert _leave(cy, group).status_code == 200
        elif change == "restricted":
            _restrict(db, asha)
        else:
            db.query(main.User).filter_by(id=asha.id).update(
                {"status": "Deleted"})
            db.commit()
        told.clear()
        seen.append(_rows(db))
        return copy

    monkeypatch.setattr(main, "_trip_copy", meanwhile)
    answer = _share(asha, *targets)
    assert _rows(db) == seen[0]
    assert (told.live, told.pushes) == ([], [])
    assert (answer.status_code, answer.json()["detail"]) == {
        "blocked": (403, "This conversation is unavailable"),
        "blocked by them": (403, "This conversation is unavailable"),
        "match gone": (404, "Match not found"),
        "left": (404, "Group not found"),
        "new key": (409, {"code": "key_changed"}),
        "restricted": (403, main._RESTRICTED_COPY),
        "deleted": (401, "Please sign in again to continue"),
    }[change]


@pg_only
def test_share_holds_up_no_block_and_the_chat_is_closed_after_it(
        PG, told, monkeypatch):
    """A block made once the share has looked for one waits for nothing, and is
    a block made just after the message."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben, chat = _pair(db, asha)
        target, blocks = _to_chat(asha, chat), []
        answer_with = main._chat_message_sent

        def meanwhile(msg):                      # saved, not yet committed
            if not blocks:
                blocks.append(client.post(
                    "/api/connect/block", headers=_headers(ben),
                    json={"blocker_email": ben.email,
                          "blocked_id": asha.handle}))
            return answer_with(msg)

        monkeypatch.setattr(main, "_chat_message_sent", meanwhile)
        _shared(_share(asha, target))
        assert blocks[0].status_code == 200
        for person in (asha, ben):
            assert client.get(
                f"/api/connect/chat/{chat}/messages?email={person.email}",
                headers=_headers(person)).status_code == 403
        assert _nothing(db, told, lambda: _share(asha, target)).status_code == 403
        _clean(db)


@pg_only
@pytest.mark.parametrize("first", ["share", "erase"])
def test_share_racing_an_erasure_leaves_no_message_without_a_chat(
        PG, told, monkeypatch, first):
    """Whoever comes second waits: the erasure then takes the new message too,
    or the share finds the chat gone. Nor does either wait for ever, though they
    want the same chat and the same group."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha = _person(db)
        ben, chat = _pair(db, asha)
        group = _made_by(db, asha, ben)
        targets = [_to_group(asha, group), _to_chat(asha, chat)]
        held, once = threading.Event(), threading.Lock()
        # Each has locked the chat by then, and changed nothing for good.
        name = "_chat_message_sent" if first == "share" else "_erase_from_groups"
        go_on = getattr(main, name)

        def wait_for_the_other(what, *args):
            if once.acquire(blocking=False):
                session = (what if first == "erase"
                           else main.Session.object_session(what))
                pid = session.connection().exec_driver_sql(
                    "SELECT pg_backend_pid()").scalar()
                held.set()
                _until_blocking(PG, pid)
            return go_on(what, *args)

        def erase():
            with PG() as mine:
                main.purge_personal_data(mine, ben.email, ben.id)

        monkeypatch.setattr(main, name, wait_for_the_other)
        calls = {"share": lambda: _share(asha, *targets), "erase": erase}
        with ThreadPoolExecutor(2) as pool:
            one = pool.submit(calls.pop(first))
            assert held.wait(30), one
            (other,) = calls.values()
            two = pool.submit(other)
            results = [one.result(60), two.result(60)]
        answer = results[0 if first == "share" else 1]
        assert answer.status_code == (200 if first == "share" else 404)
        db.rollback()
        assert db.query(main.ConnectMatch).filter_by(id=chat).count() == 0
        assert db.query(main.ConnectMessage).filter_by(match_id=chat).count() == 0
        assert db.query(main.SharedTripTarget).filter_by(
            match_id=chat).count() == 0
        _clean(db)


# ── Sharing: what it costs ───────────────────────────────────────────────────

def test_share_holds_no_connection_while_the_copy_is_made(anywhere, told,
                                                          monkeypatch):
    db = anywhere
    asha = _person(db)
    ben, chat = _pair(db, asha)
    targets = [_to_chat(asha, chat), _to_group(asha, _made_by(db, asha, ben))]
    make, held = main._trip_copy, []
    pool = db.get_bind().pool

    def look(data):
        held.append(pool.checkedout())
        return make(data)

    monkeypatch.setattr(main, "_trip_copy", look)
    db.rollback()                                # this test's own
    before = pool.checkedout()
    _shared(_share(asha, *targets))
    assert held == [before] == [0]


def test_share_costs_the_same_for_every_further_chat(db, told):
    """...and commits once before anybody is told."""
    def shared_to(kind, how_many, others=0):
        asha = _person(db)
        if kind == "chat":
            targets = [_to_chat(asha, _pair(db, asha)[1])
                       for _ in range(how_many)]
        else:
            groups = [_made_by(db, asha) for _ in range(how_many)]
            for group in groups:
                _fill(db, group, others)
            targets = [_to_group(asha, g) for g in groups]
        main._TOKEN_VERSIONS.clear()
        return _queries(db, lambda: _shared(_share(asha, *targets)))

    for kind in ("chat", "group"):
        one, two, ten = (shared_to(kind, n) for n in (1, 2, 10))
        assert ten - two == 8 * (two - one), (kind, one, two, ten)
        print(kind, one, two, ten)
    assert shared_to("group", 2, others=9) == shared_to("group", 2)


def test_share_is_one_commit(db, told, monkeypatch):
    asha = _person(db)
    targets = [_to_chat(asha, _pair(db, asha)[1]) for _ in range(3)]
    targets.append(_to_group(asha, _made_by(db, asha)))
    # Telling people commits what it writes: not what is counted here.
    monkeypatch.setattr(main, "_chat_notify_message", lambda *a: None)
    monkeypatch.setattr(main, "_group_notify_message", lambda *a: None)
    commits = []

    def note(connection):
        commits.append(connection)

    event.listen(db.get_bind(), "commit", note)
    try:
        _shared(_share(asha, *targets))
    finally:
        event.remove(db.get_bind(), "commit", note)
    assert len(commits) == 1


def test_share_that_fails_half_way_leaves_nothing(anywhere, told, monkeypatch):
    """Everything is written by then, and nothing committed."""
    db = anywhere
    asha = _person(db)
    targets = [_to_chat(asha, _pair(db, asha)[1]) for _ in range(2)]
    monkeypatch.setattr(main, "_trip_sent_to", lambda *a: 1 / 0)

    def fails():
        with pytest.raises(ZeroDivisionError):
            _share(asha, *targets)

    _nothing(db, told, fails)


@pytest.mark.parametrize("breaks", ["_push_to_devices", "ConnectNotification"])
def test_share_stands_though_nobody_could_be_told(anywhere, told, monkeypatch,
                                                  caplog, breaks):
    db = anywhere
    asha = _person(db)
    targets = [_to_chat(asha, _pair(db, asha)[1]) for _ in range(2)]
    tries = []

    def fail(*args, **columns):
        tries.append(1)
        raise RuntimeError(asha.email)

    with monkeypatch.context() as broken:
        broken.setattr(main, breaks, fail)
        answer = _shared(_share(asha, *targets))
    assert len(answer["sent"]) == len(tries) == 2    # one does not stop the next
    db.rollback()
    assert db.query(main.SharedTripTarget).count() == 2
    assert "not told: RuntimeError" in caplog.text
    assert asha.email not in caplog.text
