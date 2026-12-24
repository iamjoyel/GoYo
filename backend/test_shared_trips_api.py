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
from datetime import datetime, timedelta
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
from sqlalchemy.orm.exc import StaleDataError  # noqa: E402
# Fixtures among them: pytest finds those by name in this module.
from test_groups_api import (  # noqa: E402,F401
    PG, _account, _answer, _block, _clean_up, _close, _fill, _friend, _headers,
    _idle_maintenance, _join, _keys, _leave, _made_by, _match, _page, _pg_factory,
    _person, _queries, _remove, _restrict, _seal, _send, _send_invites, _sent,
    _set_member, _together, _until_blocking, client, pg_only)
from test_groups_deletion import (  # noqa: E402
    _ask_deletion_of, _clean as _clean_erased, _closed_for, _emptied_for,
    _erase, _one_after_the_other, _record)
from test_groups_notify import _of, told  # noqa: E402,F401
from test_groups_reports import _evidence, _report, _reports  # noqa: E402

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
    does not know of them. Nor of reports and of what an erasure leaves."""
    session.rollback()
    here = "%@groups.test"
    main._report_hits.clear()
    _clean_erased(session)
    session.query(main.ConnectReport).filter(
        main.ConnectReport.reporter_email.like(here)).delete(
            synchronize_session=False)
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

    # Each message as that chat's own send route answers it, with its card
    # besides, in the order asked.
    in_group, in_chat = answer["sent"]
    card = {**answer["trip"], "cover_url": None, "shared": True, "mine": True}
    assert (in_group["match_id"], in_group["group_ref"]) == (None, group.ref)
    assert (in_chat["match_id"], in_chat["group_ref"]) == (chat, None)
    usual = _sent(_say(asha, targets[0]))
    assert in_group["message"] == {
        **usual, "id": said.id, "client_id": client_id,
        "created_at": said.created_at, "trip": card}
    usual = _sent(_say(asha, targets[1]))
    assert in_chat["message"] == {**usual, "id": line.id,
                                  "created_at": line.created_at, "trip": card}


def test_share_tells_each_chat_what_an_ordinary_message_tells_it(db, told):
    """...but for the card, which open apps are told with it, and that a bell
    row and a push about a one-to-one chat say it is a trip."""
    asha = _person(db)
    ben, chat = _pair(db, asha)
    cy = _friend(db, asha, "Cy")
    group = _made_by(db, asha, cy)
    targets = [_to_chat(asha, chat), _to_group(asha, group)]

    def heard(call, cards=()):
        """All that was told, without the numbers, times and phone's ids."""
        db.query(main.ConnectNotification).delete()
        db.commit()
        main._GROUP_PUSHED.clear()
        told.clear()
        call()
        db.rollback()
        bells = sorted((n.user_email, n.type, n.payload)
                       for n in db.query(main.ConnectNotification))
        assert [e["type"] for _, e in told.live if "trip" in e["message"]] == (
            list(cards))
        live = [(who, {**e, "message": {
            k: v for k, v in e["message"].items()
            if k not in ("id", "client_id", "created_at", "trip")}})
            for who, e in told.live]
        return bells, live, list(told.pushes)

    usual = heard(lambda: [_sent(_say(asha, t)) for t in targets])
    bells, live, pushes = heard(lambda: _shared(_share(asha, *targets)),
                                cards=["message"] + ["group_message"] * 2)
    assert live == usual[1] and len(live) == 3
    # To the byte, as it has always been.
    line = (ben.email, "message",
            f'{{"match_id": {chat}, "text": "New message"}}')
    buzz = ([ben.email], "message", {"match_id": chat})
    assert line in usual[0] and buzz in usual[2]
    trip = (ben.email, "message",
            f'{{"match_id": {chat}, "text": "Someone shared a trip with you", '
            '"kind": "trip"}')
    assert bells == sorted(trip if b == line else b for b in usual[0])
    assert pushes == [
        ([ben.email], "message", {"match_id": chat, "kind": "trip"})
        if p == buzz else p for p in usual[2]]
    assert len(bells) == len(pushes) == 2


def test_share_says_no_more_in_the_bell_when_its_words_are_not_sealed(db, told):
    """An ordinary message that is not sealed is quoted there."""
    asha = _person(db)
    ben, chat = _pair(db, asha)
    told.clear()
    _shared(_share(asha, {"match_id": chat, "text": "Edinburgh with Ashalata"}))
    row = db.query(main.ConnectNotification).one()
    assert (row.user_email, json.loads(row.payload)) == (ben.email, {
        "match_id": chat, "text": "Someone shared a trip with you",
        "kind": "trip"})
    assert told.pushes == [([ben.email], "message",
                            {"match_id": chat, "kind": "trip"})]


def test_share_gives_open_phones_the_card_the_chat_shows(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    spot = _place(db)
    _picture(db, spot)
    told.clear()
    _shared(_share(asha, _to_chat(asha, chat), plan=_plan("A", ids=(spot,))))
    [(who, heard)] = told.live
    said = _chat(ben, chat)[-1]
    assert who == ben.email and heard == {
        "type": "message", "match_id": chat, "quiet": False, "message": {
            k: said[k] for k in ("id", "mine", "text", "encrypted", "audio_url",
                                 "audio_secs", "created_at", "trip")}}
    assert heard["message"]["trip"] == {
        **said["trip"], "title": "Spring in Edinburgh", "shared": True,
        "mine": False, "cover_url": "/uploads/spot.jpg"}


def test_share_is_told_though_its_card_cannot_be_looked_up(
        anywhere, told, monkeypatch, caplog):
    """As the ordinary message that carries it. The next time the chat is read
    the card is there."""
    db = anywhere
    asha = _person(db, "Ashalata")
    chats = [_pair(db, asha, name) for name in ("Benedikt", "Cyprian")]
    targets = [_to_chat(asha, chat) for _, chat in chats]
    look = main._trip_cards

    def fails(session, *args):
        if not told.pushes:
            return look(session, *args)
        # As the database does it: on Postgres nothing more works after this.
        session.execute(main.text("SELECT :who FROM no_such_table"),
                        {"who": asha.email})

    told.clear()
    with monkeypatch.context() as broken:
        broken.setattr(main, "_trip_cards", fails)
        sent = _shared(_share(asha, *targets))["sent"]
    assert [(who, e["type"], e["message"]["id"], "trip" in e["message"])
            for who, e in told.live] == [
        (ben.email, "message", s["message"]["id"], False)
        for (ben, _), s in zip(chats, sent)]
    assert told.pushed("message") == _of(*(p for p, _ in chats))
    db.rollback()
    assert db.query(main.ConnectNotification).count() == 2
    assert _cards(*chats[0])["shared"] is True
    assert caplog.text.count("card not found") == 2
    assert asha.email not in caplog.text


@pytest.mark.parametrize("muted", [False, True])
def test_share_to_a_muted_chat_rings_nowhere(anywhere, monkeypatch, muted):
    """Not with `told`, which stands in for what decides who gets a push."""
    db = anywhere
    asha = _person(db)
    ben, chat = _pair(db, asha)
    db.add(main.PushDevice(user_email=ben.email, token=uuid.uuid4().hex,
                           platform="android", created_at=NOW, last_seen_at=NOW))
    if muted:
        db.add(main.ConnectMute(match_id=chat, user_email=ben.email,
                                created_at=NOW))
    db.commit()
    queued = []
    monkeypatch.setattr(main, "_PUSH_SENDER", object())
    monkeypatch.setattr(main, "_PUSH_POOL", SimpleNamespace(
        submit=lambda send, tokens, *what: queued.append((len(tokens), *what))))
    try:
        _shared(_share(asha, _to_chat(asha, chat)))
        assert queued == ([] if muted else [
            (1, "message", {"match_id": chat, "kind": "trip"})])
        db.rollback()
        assert db.query(main.ConnectNotification).filter_by(
            user_email=ben.email).count() == (0 if muted else 1)
    finally:
        db.rollback()
        for table in (main.PushDevice, main.ConnectMute):
            db.query(table).filter_by(user_email=ben.email).delete()
        db.commit()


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


def test_share_has_a_daily_allowance_too(db, told, monkeypatch):
    """Every one can store as much as a long trip takes, and stays."""
    monkeypatch.setattr(main, "_TRIP_SHARES_PER_DAY", 2)
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    for _ in range(2):
        _shared(_share(asha, target))
    answer = _nothing(db, told, lambda: _share(asha, target))
    assert answer.status_code == 429
    assert answer.headers["retry-after"] == "86400"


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

def test_share_judges_a_spot_by_what_goyo_calls_it_now(db, told):
    """The phone's plan can be old, and whoever opens the trip is given the
    spot as it is today: its name now, and its place on the map."""
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    renamed, inside, other = (_place(db) for _ in range(3))
    db.query(main.Place).filter_by(id=renamed).update(
        {"place_name": f"{STAY} Clock Tower"})
    db.query(main.Place).filter_by(id=inside).update(
        {"latitude": 55.95281, "longitude": -3.18959})
    db.commit()
    plan = _plan("Clock Tower", "Palm Court", "Calton Hill",
                 ids=(renamed, inside, other))
    trip = _shared(_share(asha, target, plan=plan))["trip"]
    row = db.query(main.SharedTrip).filter_by(ref=trip["ref"]).one()
    assert row.cover_place_id == other
    spots = [leg for leg in json.loads(row.copy_json)["plan"]["days"][0]["legs"]
             if leg["kind"] == "spot"]
    assert spots[:2] == [{"kind": "spot"}] * 2
    assert (spots[2]["name"], spots[2]["place_id"]) == ("Calton Hill", other)
    opened = client.get(f"/api/connect/trips/{trip['ref']}",
                        headers=_headers(asha))
    assert STAY not in opened.text and "Clock Tower" not in opened.text
    assert [p["id"] for p in opened.json()["places"]] == [other]
    # With the stay in it there is nothing to hide.
    trip = _shared(_share(asha, target, plan=plan, include_stay=True))["trip"]
    row = db.query(main.SharedTrip).filter_by(ref=trip["ref"]).one()
    assert row.copy_json.count('"place_id"') == 3


def test_stop_by_deleting_takes_its_rows_in_the_order_an_erasure_does(
        anywhere, told):
    """Likes, message, target. The other way round, each could hold what the
    other waits for, and the erasure or the delete was undone."""
    db = anywhere
    asha = _person(db)
    ben, chat = _pair(db, asha)
    sent = _shared(_share(asha, _to_chat(asha, chat)))["sent"][0]["message"]
    written, engine = [], db.get_bind()

    def note(conn, cursor, statement, *rest):
        words = statement.split()
        if words[0] in ("UPDATE", "DELETE"):
            written.append(words[1 if words[0] == "UPDATE" else 2])

    event.listen(engine, "before_cursor_execute", note)
    try:
        assert client.delete(
            f"/api/connect/chat/{chat}/messages/{sent['id']}",
            headers=_headers(asha), params={"email": asha.email}
        ).status_code == 200
    finally:
        event.remove(engine, "before_cursor_execute", note)
    assert written == ["connect_message_likes", "connect_messages",
                       "shared_trip_targets"]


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


def test_share_again_after_the_message_was_deleted_shows_none(db, told):
    """Without words and not marked, it would look like one that is empty."""
    asha = _person(db)
    ben, chat = _pair(db, asha)
    client_id = uuid.uuid4().hex
    first = _shared(_share(asha, _to_chat(asha, chat), client_id=client_id))
    assert client.delete(
        f"/api/connect/chat/{chat}/messages/{first['sent'][0]['message']['id']}",
        headers=_headers(asha), params={"email": asha.email}).status_code == 200
    again = _shared(_share(asha, client_id=client_id))
    assert again["sent"] == [{**first["sent"][0], "message": None}]


def test_share_can_be_asked_about_again_only_so_often(db, told, monkeypatch):
    monkeypatch.setattr(main, "_TRIP_TRIES_PER_HOUR", 3)
    asha = _person(db)
    target = {"match_id": _pair(db, asha)[1], "text": "A trip"}
    first = uuid.uuid4().hex
    for _ in range(3):
        _shared(_share(asha, target, client_id=first))
    assert _share(asha, target, client_id=first).status_code == 429


def test_share_stops_at_a_block_however_the_address_is_spelled(db, told):
    """An old account can have capitals in its address, and a block has none."""
    asha = _person(db)
    ben, chat = _pair(db, asha)
    spelled = ben.email.upper()
    db.query(main.User).filter_by(id=ben.id).update({"email": spelled})
    db.query(main.ConnectProfile).filter_by(user_email=ben.email).update(
        {"user_email": spelled})
    for side in ("user_a", "user_b"):
        db.query(main.ConnectMatch).filter(
            main.ConnectMatch.id == chat,
            getattr(main.ConnectMatch, side) == ben.email).update({side: spelled})
    db.add(main.ConnectBlock(blocker_email=ben.email, blocked_email=asha.email))
    db.commit()
    try:
        answer = _nothing(db, told, lambda: _share(
            asha, {"match_id": chat, "text": "A trip"}))
        assert (answer.status_code, answer.json()["detail"]) == (
            403, "This conversation is unavailable")
    finally:
        for model, field in ((main.User, "email"),
                             (main.ConnectProfile, "user_email")):
            db.query(model).filter(getattr(model, field) == spelled).update(
                {field: ben.email})
        for side in ("user_a", "user_b"):
            db.query(main.ConnectMatch).filter(
                getattr(main.ConnectMatch, side) == spelled).update(
                {side: ben.email})
        db.commit()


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

        mine, theirs = of(asha, groups), of(ben, groups[::-1])
        # Each waits with its first group locked until the other has one too, or
        # has had time to. Were they taken as named, both would hold what the
        # other waits for.
        lock, both = main._lock_group, threading.Barrier(2)
        first = threading.local()

        def holds_one(session, group_id):
            group = lock(session, group_id)
            if not getattr(first, "had", False):
                first.had = True
                try:
                    both.wait(timeout=0.5)
                except threading.BrokenBarrierError:
                    pass
            return group

        monkeypatch.setattr(main, "_lock_group", holds_one)
        answers = _together(monkeypatch, lambda: _share(asha, *mine),
                            lambda: _share(ben, *theirs), at="_trip_copy")
        assert [a.status_code for a in answers] == [200, 200], answers
        _clean(db)


# ── Sharing: what changes while the copy is made ─────────────────────────────

@pytest.mark.parametrize("change", [
    "blocked", "blocked by them", "match gone", "left", "new key", "restricted",
    "deleted", "renamed"])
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

    def meanwhile(*args):
        copy = make(*args)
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
        elif change == "renamed":
            user = db.query(main.User).filter_by(id=asha.id).one()
            new = f"new-{asha.email}"
            main._move_account_email(db, user, asha.email, new)
            user.email = new
            db.commit()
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
        "renamed": (409, "Please try again in a moment."),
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

    def look(*args):
        held.append(pool.checkedout())
        return make(*args)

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


# ── The card in chat ─────────────────────────────────────────────────────────

NOT_SHARED = {"ref": None, "title": None, "destination": None,
              "start_date": None, "end_date": None, "days": None,
              "cover_url": None, "shared": False}


def _asked(person, path):
    answer = client.get(f"/api/connect/{path}", headers=_headers(person))
    assert answer.status_code == 200, answer.text
    assert "@" not in answer.text and "1990-04-17" not in answer.text
    return answer


def _chat(person, chat, mark_read="false"):
    """The messages of a one-to-one chat or of a group, as this person's phone
    is told them."""
    if isinstance(chat, int):
        # This one is asked for by address, and does not repeat it.
        path = f"chat/{chat}/messages?email={person.email}&mark_read={mark_read}"
    else:
        path = f"groups/{chat.ref}/messages"
    return _asked(person, path).json()["messages"]


def _last(person, chat):
    """That chat's newest message, as it stands in the list of chats."""
    if isinstance(chat, int):
        answer = client.get(f"/api/connect/matches/{person.email}",
                            headers=_headers(person))
        assert answer.status_code == 200, answer.text
        return next(m["last_message"] for m in answer.json()["matches"]
                    if m["match_id"] == chat)
    return next(g["last_message"] for g in _asked(person, "groups").json()["groups"]
                if g["ref"] == chat.ref)


def _cards(person, chat):
    """The one card this person sees there: in the chat, and in its list."""
    said = [m for m in _chat(person, chat) if m.get("kind") != "system"]
    assert [("trip" in m) for m in said] == [True], said
    assert _last(person, chat)["trip"] == said[0]["trip"]
    return said[0]["trip"]


def _open(db):
    """The targets that a trip can be opened from now."""
    db.rollback()
    return {i for (i,) in main._open_trips(db, main.SharedTripTarget.id)}


def _picture(db, place_id, url="/uploads/spot.jpg", **columns):
    db.query(main.Place).filter_by(id=place_id).update(
        {"image_url": url, **columns})
    db.commit()


def _both(db):
    """Asha and Ben, their chat, and a group of the two with Asha its admin."""
    asha = _person(db, "Ashalata")
    ben, chat = _pair(db, asha, "Benedikt")
    return asha, ben, chat, _made_by(db, asha, ben)


def _target_in(person, chat):
    return (_to_chat if isinstance(chat, int) else _to_group)(person, chat)


def _bytes(answer):
    return json.dumps(answer, separators=(",", ":"), ensure_ascii=False)


def test_card_changes_nothing_in_a_chat_without_trips(anywhere, told):
    """Compared with the whole answer written out, not with another request."""
    db = anywhere
    asha, ben, chat, _ = _both(db)
    db.add_all([
        main.ConnectMessage(match_id=chat, sender_email=asha.email, text="hi",
                            encrypted=False, created_at=NOW, read=True),
        main.ConnectMessage(match_id=chat, sender_email=ben.email, text="",
                            encrypted=False, created_at=NOW, read=False,
                            deleted_at=NOW)])
    db.commit()
    first, second = [i for (i,) in db.query(main.ConnectMessage.id).filter_by(
        match_id=chat).order_by(main.ConnectMessage.id)]
    db.add(main.ConnectMessage(
        match_id=chat, sender_email=ben.email, text="c2VhbGVk", encrypted=True,
        created_at=NOW, read=False, reply_to_id=first, edited_at=NOW))
    db.commit()
    third = db.query(main.func.max(main.ConnectMessage.id)).scalar()
    matched_at = db.query(main.ConnectMatch.created_at).filter_by(id=chat).scalar()
    db.rollback()

    listed = client.get(f"/api/connect/matches/{asha.email}",
                        headers=_headers(asha))
    assert listed.text == _bytes({"matches": [{
        "match_id": chat, "matched_at": matched_at,
        "other": listed.json()["matches"][0]["other"],
        "last_message": {"text": "c2VhbGVk", "voice": False, "deleted": False,
                         "encrypted": True, "mine": False, "created_at": NOW},
        "unread": 2, "muted": False}]})
    page = _asked(asha, f"chat/{chat}/messages?email={asha.email}")
    assert page.text == _bytes({"messages": [
        {"id": first, "mine": True, "text": "hi", "encrypted": False,
         "audio_url": None, "audio_secs": None, "created_at": NOW, "read": True,
         "reply_to": None, "likes": 0, "liked_by_me": False, "edited": False,
         "deleted": False},
        {"id": second, "mine": False, "text": "", "encrypted": False,
         "audio_url": None, "audio_secs": None, "created_at": NOW, "read": True,
         "reply_to": None, "likes": 0, "liked_by_me": False, "edited": False,
         "deleted": True},
        {"id": third, "mine": False, "text": "c2VhbGVk", "encrypted": True,
         "audio_url": None, "audio_secs": None, "created_at": NOW, "read": True,
         "reply_to": {"id": first, "mine": True, "text": "hi",
                      "encrypted": False, "voice": False, "deleted": False},
         "likes": 0, "liked_by_me": False, "edited": True, "deleted": False}]})


def test_card_changes_nothing_in_a_group_without_trips(anywhere, told):
    db = anywhere
    asha, ben, _, group = _both(db)
    row = main.ConnectGroupMessage
    db.query(row).filter_by(group_id=group.id).delete()
    db.add(row(group_id=group.id, sender_id=ben.id, kind="text",
               text="c2VhbGVk", encrypted=True, key_version=1,
               client_id="theirs", created_at=NOW))
    db.commit()
    said = db.query(row.id).filter_by(group_id=group.id).scalar()
    _set_member(db, group, asha, first_message_id=1, last_read_id=None)

    page = _asked(asha, f"groups/{group.ref}/messages")
    assert page.text == _bytes({"messages": [{
        "id": said, "kind": "text", "mine": False,
        "sender": {"public_id": ben.handle, "name": "Benedikt",
                   "photo_url": ben.photo},
        "subject": None, "text": "c2VhbGVk", "encrypted": True,
        "key_version": 1, "deleted": False, "hidden": False, "client_id": None,
        "reply_to_id": None, "created_at": NOW, "edited_at": None, "likes": 0,
        "liked": False}], "replies": {}, "has_more": False,
        "last_read_id": None})
    assert _asked(asha, "groups").text == _bytes({"groups": [{
        "ref": group.ref, "name": "Skye in May", "photo_url": None, "people": 2,
        "role": "admin", "muted": False, "unread": 1,
        "last_message": {
            "id": said, "kind": "text", "text": "c2VhbGVk", "encrypted": True,
            "key_version": 1, "deleted": False, "hidden": False, "mine": False,
            "sender_name": "Benedikt", "created_at": NOW}}],
        "invitations": [], "kept": []})


def test_card_is_the_same_wherever_the_message_is_shown(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    spot = _place(db)
    _picture(db, spot)
    client_id = uuid.uuid4().hex
    targets = [_to_chat(asha, chat), _to_group(asha, group)]
    answer = _shared(_share(asha, *targets, plan=_plan("Calton Hill", ids=(spot,)),
                            client_id=client_id))
    # All nine, and nothing else: no address, account, spot or stay.
    card = {"ref": answer["trip"]["ref"], "title": "Spring in Edinburgh",
            "destination": "Edinburgh", "start_date": "2027-05-01",
            "end_date": "2027-05-01", "days": 1,
            "cover_url": "/uploads/spot.jpg", "shared": True, "mine": True}
    assert [entry["message"]["trip"] for entry in answer["sent"]] == [card] * 2
    assert _shared(_share(asha, client_id=client_id)) == answer
    for where in (chat, group):
        assert _cards(asha, where) == card
        assert _cards(ben, where) == {**card, "mine": False}
    # What says "mine" is who shared it, and not who asks for the trip.
    _shared(_share(ben, _to_chat(ben, chat), title="Ben's"))
    assert [(m["trip"]["title"], m["trip"]["mine"]) for m in _chat(asha, chat)] == [
        ("Spring in Edinburgh", True), ("Ben's", False)]


def test_card_leaves_the_messages_around_it_as_they_were(db, told):
    asha, ben, chat, group = _both(db)
    for where in (chat, group):
        _sent(_say(ben, _target_in(ben, where)))
        before, usual = _chat(asha, where), _last(asha, where)
        _shared(_share(asha, _target_in(asha, where)))
        *around, carries = _chat(asha, where)
        assert around == before
        assert set(carries) == {*before[-1], "trip"}
        assert set(_last(asha, where)) == {*usual, "trip"}
        _sent(_say(ben, _target_in(ben, where)))
        assert set(_last(asha, where)) == set(usual)


@pytest.mark.parametrize("why", [
    "stopped", "suspended", "deleted", "under age", "not sent here",
    "trip gone"])
@pytest.mark.parametrize("where", ["chat", "group"])
def test_card_that_cannot_be_opened_says_only_that(anywhere, told, where, why):
    """...whatever the reason, to both of them."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    here, other = (chat, group) if where == "chat" else (group, chat)
    _shared(_share(asha, _target_in(asha, here), _target_in(asha, other)))
    trip, target = main.SharedTrip, main.SharedTripTarget
    column = target.match_id if where == "chat" else target.group_id
    mine = db.query(target).filter(column.isnot(None))
    whole, alone = _cards(ben, here), why in ("stopped", "not sent here")
    assert whole["shared"] and len(_open(db)) == 2
    if why == "stopped":
        mine.update({"revoked_at": NOW}, synchronize_session=False)
    elif why == "not sent here":
        mine.delete(synchronize_session=False)
    elif why == "trip gone":
        db.query(target).delete()
        db.query(trip).delete()
    else:
        db.query(main.User).filter_by(id=asha.id).update(
            {"dob": "2015-01-01"} if why == "under age"
            else {"status": why.capitalize()})
    db.commit()

    # Their own phone is signed out by some of these.
    people = [ben, asha] if alone or why == "trip gone" else [ben]
    for person in people:
        assert _cards(person, here) == {**NOT_SHARED, "mine": person is asha}
        assert _cards(person, other)["shared"] is alone
    assert len(_open(db)) == (1 if alone else 0)
    if why in ("suspended", "deleted", "under age"):
        db.query(main.User).filter_by(id=asha.id).update(
            {"status": "Active", "dob": "1990-04-17"})
        db.commit()
        assert _cards(ben, here) == whole


@pytest.mark.parametrize("where", ["chat", "group"])
def test_card_goes_with_its_message(anywhere, told, where):
    """An older release deletes the message and knows nothing of the target, so
    the message has to count by itself."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    here = chat if where == "chat" else group
    _shared(_share(asha, _target_in(asha, here)))
    table = main.ConnectMessage if where == "chat" else main.ConnectGroupMessage
    row = db.query(table).filter(table.shared_trip_id.isnot(None))
    assert len(_open(db)) == 1
    row.update({"deleted_at": NOW, "text": ""}, synchronize_session=False)
    db.commit()
    assert db.query(main.SharedTripTarget.revoked_at).scalar() is None
    assert _open(db) == set()
    for person in (asha, ben):
        assert "trip" not in _chat(person, here)[-1]
        assert "trip" not in _last(person, here)
        assert _chat(person, here)[-1]["deleted"] is True
    row.delete(synchronize_session=False)
    db.commit()
    assert _open(db) == set()


def test_card_of_somebody_they_blocked_is_not_shown_in_a_group(anywhere, told):
    db = anywhere
    asha, ben, _, group = _both(db)
    _shared(_share(asha, _to_group(asha, group)))
    _block(db, ben, asha)
    said, last = _chat(ben, group)[-1], _last(ben, group)
    for shown in (said, last):
        assert (shown["hidden"], shown["text"]) == (True, None)
        assert "trip" not in shown
    # Which nobody else can tell, the blocked person least of all.
    assert _cards(asha, group)["shared"] is True


def test_card_from_before_they_joined_is_not_shown(db, told):
    asha, ben, _, group = _both(db)
    cy = _friend(db, asha, "Cyprian")
    target = _to_group(asha, group)
    _shared(_share(asha, target))
    # A reply to it from after they joined gives it away no more than the card.
    first = _chat(asha, group)[-1]["id"]
    assert _send_invites(asha, group, [cy]).status_code == 200
    assert _answer(cy, group, "accept").status_code == 200
    now = _to_group(asha, group)
    _sent(_send(asha, group, now["text"], now["key_version"], reply_to_id=first))
    page = _asked(cy, f"groups/{group.ref}/messages")
    assert "trip" not in page.text and "Spring" not in page.text
    assert page.json()["messages"][-1]["reply_to_id"] is None
    assert "trip" not in _last(cy, group)


def test_card_cover_is_looked_up_each_time_from_an_approved_spot(anywhere, told):
    db = anywhere
    asha, ben, chat, _ = _both(db)
    spot = _place(db)
    _picture(db, spot)
    _shared(_share(asha, _to_chat(asha, chat), plan=_plan("A", ids=(spot,))))
    for url, status, cover in (
            ("/uploads/spot.jpg", "approved", "/uploads/spot.jpg"),
            ("/uploads/new.jpg", "approved", "/uploads/new.jpg"),
            ("/uploads/new.jpg", "pending", None),
            ("/uploads/new.jpg", "rejected", None),
            ("/uploads/new.jpg", None, None),
            ("", "approved", None), (None, "approved", None)):
        # Pending is shown to whoever added it elsewhere, and here to nobody.
        _picture(db, spot, url, status=status, created_by=asha.email)
        assert [_cards(p, chat)["cover_url"] for p in (asha, ben)] == [cover] * 2
    db.query(main.Place).filter_by(id=spot).delete()
    db.commit()
    assert _cards(ben, chat)["cover_url"] is None
    assert _cards(ben, chat)["shared"] is True
    # A trip with no cover to look up.
    asha, ben, chat, _ = _both(db)
    _shared(_share(asha, _to_chat(asha, chat)))
    assert _cards(ben, chat)["cover_url"] is None


def test_card_is_not_mixed_up_with_one_of_the_same_number(anywhere, told):
    """The messages of groups and of one-to-one chats are numbered apart."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    _shared(_share(asha, _to_chat(asha, chat), title="To Ben"))
    _shared(_share(asha, _to_group(asha, group), title="To the group"))
    same = 1_000_000 + random.randrange(1_000_000)
    for table, column in ((main.ConnectMessage, "match_id"),
                          (main.ConnectGroupMessage, "group_id")):
        db.query(table).filter(table.shared_trip_id.isnot(None)).update(
            {"id": same}, synchronize_session=False)
        db.query(main.SharedTripTarget).filter(
            getattr(main.SharedTripTarget, column).isnot(None)).update(
                {"message_id": same}, synchronize_session=False)
    db.commit()
    assert _chat(ben, chat)[-1]["trip"]["title"] == "To Ben"
    assert _chat(ben, group)[-1]["trip"]["title"] == "To the group"
    db.query(main.SharedTripTarget).filter(
        main.SharedTripTarget.match_id.isnot(None)).update(
            {"revoked_at": NOW}, synchronize_session=False)
    db.commit()
    assert _chat(ben, chat)[-1]["trip"]["shared"] is False
    assert _chat(ben, group)[-1]["trip"]["shared"] is True


def test_card_is_not_repeated_in_a_quote(db, told):
    """A quote says the words of the message, as of any other."""
    asha, ben, chat, group = _both(db)
    said = [entry["message"]["id"] for entry in _shared(_share(
        asha, _to_chat(asha, chat), _to_group(asha, group)))["sent"]]
    answer = client.post(
        f"/api/connect/chat/{chat}/messages", headers=_headers(ben),
        json={"sender_email": ben.email, "text": "yes", "reply_to_id": said[0]})
    assert answer.status_code == 200, answer.text
    assert set(_chat(asha, chat)[-1]["reply_to"]) == {
        "id", "mine", "text", "encrypted", "voice", "deleted"}
    target = _to_group(ben, group)
    _sent(_send(ben, group, target["text"], reply_to_id=said[1]))
    page = _asked(asha, f"groups/{group.ref}/messages?limit=1").json()
    assert page["messages"][0]["reply_to_id"] == said[1]
    assert "trip" not in page["replies"][str(said[1])]


def test_card_stays_on_a_group_message_that_changes(anywhere, told):
    """A phone puts what it is told in place of what it had."""
    db = anywhere
    asha, ben, _, group = _both(db)
    target = _to_group(asha, group)
    told.clear()
    sent = _shared(_share(asha, target))["sent"][0]["message"]
    path = f"/api/connect/groups/{group.ref}/messages/{sent['id']}"
    edited = client.patch(path, headers=_headers(asha), json={
        k: target[k] for k in ("text", "encrypted", "key_version")})
    assert edited.status_code == 200, edited.text
    assert edited.json()["trip"] == sent["trip"]
    assert client.post(f"{path}/like", headers=_headers(ben),
                       json={"liked": True}).status_code == 200
    for kind, times in (("group_message", 1), ("group_message_changed", 2)):
        heard = [(who, e["message"]["trip"]) for who, e in told.live
                 if e["type"] == kind]
        assert sorted(heard, key=lambda h: h[0]) == sorted(
            [(asha.email, sent["trip"]),
             (ben.email, {**sent["trip"], "mine": False})] * times,
            key=lambda h: h[0])
    told.clear()
    assert client.delete(path, headers=_headers(asha)).status_code == 200
    assert told.live and all("trip" not in e["message"] for _, e in told.live)


def _numbered_alike(db):
    """Give the one-to-one message and the group's that carry a trip one and
    the same number, as two tables that count apart can."""
    same = 1_000_000 + random.randrange(1_000_000)
    for table in (main.ConnectMessage, main.ConnectGroupMessage):
        assert db.query(table).filter(table.shared_trip_id.isnot(None)).update(
            {"id": same}, synchronize_session=False) == 1
    db.query(main.SharedTripTarget).update({"message_id": same})
    db.commit()
    return same


def test_card_of_one_share_in_two_chats_whose_messages_are_numbered_alike(
        anywhere, told):
    """Here the trip is the same too, so only the chat tells them apart."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref = _shared(_share(asha, _to_chat(asha, chat),
                         _to_group(asha, group)))["trip"]["ref"]
    _numbered_alike(db)
    target = main.SharedTripTarget
    in_chat, in_group = (db.query(target.id).filter(c.isnot(None)).scalar()
                         for c in (target.match_id, target.group_id))
    assert _open(db) == {in_chat, in_group}
    mine = db.query(target).filter_by(id=in_chat)
    mine.update({"revoked_at": NOW})
    db.commit()
    assert _open(db) == {in_group}
    assert _cards(ben, chat)["shared"] is False
    assert _cards(ben, group)["shared"] is True
    assert _opened(ben, ref)["shared"] is True
    mine.update({"revoked_at": None})
    db.query(main.ConnectMessage).filter_by(match_id=chat).update(
        {"deleted_at": NOW})
    db.commit()
    assert _open(db) == {in_group}
    assert _cards(ben, group)["shared"] is True


def test_card_needs_its_message_to_carry_that_very_trip(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    for where in (chat, group):
        _shared(_share(asha, _target_in(asha, where)))
    assert len(_open(db)) == 2
    first, second = [i for (i,) in db.query(main.SharedTrip.id).order_by(
        main.SharedTrip.id)]
    for table, other in ((main.ConnectMessage, second),
                         (main.ConnectGroupMessage, first)):
        db.query(table).filter(table.shared_trip_id.isnot(None)).update(
            {"shared_trip_id": other}, synchronize_session=False)
    db.commit()
    assert _open(db) == set()


def test_cards_cost_one_query_however_many_and_none_without(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    seen = []

    def note(conn, cursor, statement, *rest):
        seen.append(statement)

    def cost(where):
        return (_queries(db, lambda: _chat(ben, where)),
                _queries(db, lambda: _last(ben, where)))

    for where in (chat, group):
        for person in (ben, ben, asha):
            _sent(_say(person, _target_in(person, where)))
        cost(where)                      # the first time looks up the session
        none = cost(where)
        _shared(_share(asha, _target_in(asha, where)))
        one = cost(where)
        assert one == tuple(n + 1 for n in none)
        for n in range(7):
            _shared(_share(asha if n % 2 else ben,
                           _target_in(asha if n % 2 else ben, where)))
        event.listen(db.get_bind(), "before_cursor_execute", note)
        try:
            assert cost(where) == one
            assert sum("trip" in m for m in _chat(ben, where)) == 8
        finally:
            event.remove(db.get_bind(), "before_cursor_execute", note)
    assert seen and not any("copy_json" in statement for statement in seen)


# ── Opening a trip ───────────────────────────────────────────────────────────

def _get(person, ref):
    return client.get(f"/api/connect/trips/{ref}", headers=_headers(person))


def _opened(person, ref):
    """The whole trip, as this person's phone is given it."""
    answer = _get(person, ref)
    assert answer.status_code == 200, answer.text
    for secret in ("@", "1990-04-17", "Surname", "owner", "vegan"):
        assert secret not in answer.text, secret
    return answer.json()


def _not_found(person, ref):
    """Refused, and to the byte as a trip that never was is."""
    refused, made_up = _get(person, ref), _get(person, uuid.uuid4().hex)
    assert (refused.status_code, refused.content) == (
        404, b'{"detail":"Trip not found"}')
    assert (made_up.status_code, made_up.content) == (404, refused.content)
    drop = ("date", "x-request-id", "x-response-time")
    assert [h for h in refused.headers.items() if h[0] not in drop] == [
        h for h in made_up.headers.items() if h[0] not in drop]


def _sent_there(person, *chats, **fields):
    """(the trip's ref, {"chat" or "group": the message that carries it})"""
    answer = _shared(_share(person, *(_target_in(person, c) for c in chats),
                            **fields))
    return answer["trip"]["ref"], {
        "chat" if isinstance(c, int) else "group": s["message"]["id"]
        for c, s in zip(chats, answer["sent"])}


def _stop(person, ref, kind, message_id):
    return client.delete(
        f"/api/connect/trips/{ref}/targets/{kind}/{message_id}",
        headers=_headers(person))


def _stopped(person, ref, sent, kind):
    answer = _stop(person, ref, kind, sent[kind])
    assert (answer.status_code, answer.json()) == (200, {"ok": True}), answer.text


def test_open_gives_the_whole_trip_to_whoever_was_sent_it(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    cy = _friend(db, asha, "Cyprian")
    assert _send_invites(asha, group, [cy]).status_code == 200
    assert _answer(cy, group, "accept").status_code == 200
    spot = _place(db)
    _picture(db, spot, place_name="Calton Hill")
    plan, payload = _plan("Calton Hill", ids=(spot,)), _payload(
        area={"name": "City of Edinburgh", "osm_type": "relation",
              "osm_id": 1920901, "bbox": [55.8, 56.0, -3.4, -3.0]})
    ref, _ = _sent_there(asha, group, plan=plan, payload=payload)
    kept = shared_trip.build_copy(plan, payload, include_stay=False)
    whole = _opened(cy, ref)
    # All of it, and nothing else: not who sent it, nor where else it went.
    place = whole.pop("places")
    assert whole == {
        "ref": ref, "title": "Spring in Edinburgh", "destination": "Edinburgh",
        "start_date": "2027-05-01", "end_date": "2027-05-01", "days": 1,
        "cover_url": "/uploads/spot.jpg", "shared": True, "mine": False,
        "plan": kept.plan, "payload": kept.payload}
    assert whole["payload"]["area"]["osm_id"] == 1920901
    assert [p["id"] for p in place] == [spot]
    assert _opened(asha, ref) == {**whole, "mine": True, "places": place}
    assert "no-store" in _get(cy, ref).headers["cache-control"]


def test_open_in_a_one_to_one_chat_is_for_the_two_of_them(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    dee = _friend(db, asha, "Deepika")
    _match(db, ben, dee)
    ref, _ = _sent_there(asha, chat)
    assert _opened(ben, ref)["mine"] is False
    # A friend of both who knows the ref, and somebody who knows nobody.
    for outsider in (dee, _person(db, "Zeb")):
        _not_found(outsider, ref)
    for odd in ("%20", "%00", "a%00b", ref.swapcase(), "x" * 3000, "..%2f" + ref,
                "%ED%A0%80", "%F0%9F%8F%94"):
        assert _get(ben, odd).status_code in (400, 404), odd


@pytest.mark.parametrize("why", [
    "removed", "left", "declined", "invited", "closed", "never in it",
    "joined after", "no starting point", "blocked the sender"])
def test_open_from_a_group_ends_with_reading_it(anywhere, told, why):
    db = anywhere
    asha, ben, _, group = _both(db)
    ref, sent = _sent_there(asha, group)
    whole = _opened(ben, ref)
    reader = ben
    if why == "removed":
        assert _remove(asha, group, ben).status_code == 200
    elif why == "left":
        assert _leave(ben, group).status_code == 200
    elif why == "closed":
        assert _close(asha, group).status_code == 200
    elif why == "declined":
        _set_member(db, group, ben, status="declined")
    elif why == "invited":
        reader = _friend(db, asha, "Cyprian")
        assert _send_invites(asha, group, [reader]).status_code == 200
    elif why == "never in it":
        reader = _friend(db, asha, "Cyprian")
    elif why == "joined after":
        reader = _friend(db, asha, "Cyprian")
        assert _send_invites(asha, group, [reader]).status_code == 200
        assert _answer(reader, group, "accept").status_code == 200
    elif why == "no starting point":
        _set_member(db, group, ben, first_message_id=None)
    else:
        _block(db, ben, asha)
    _not_found(reader, ref)
    assert _opened(asha, ref) == {**whole, "mine": True}
    if why == "invited":
        # They read from their own joining line, which came after it.
        assert _answer(reader, group, "accept").status_code == 200
        _not_found(reader, ref)
    if why == "joined after":
        # From the very message that carries it, they would.
        for first, status in ((sent["group"] + 1, 404), (sent["group"], 200)):
            _set_member(db, group, reader, first_message_id=first)
            assert _get(reader, ref).status_code == status


def test_open_by_somebody_the_sender_blocked_goes_on_in_a_group(anywhere, told):
    """...or they would learn of it. A one-to-one chat closes for both."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    in_chat, in_group = (_sent_there(asha, c)[0] for c in (chat, group))
    in_both, _ = _sent_there(asha, chat, group)
    _block(db, asha, ben)
    _not_found(ben, in_chat)
    assert _opened(ben, in_group)["shared"] and _opened(ben, in_both)["shared"]
    db.query(main.ConnectBlock).filter_by(blocker_email=asha.email).delete()
    _block(db, ben, asha)
    for ref in (in_chat, in_group, in_both):
        _not_found(ben, ref)
        assert _opened(asha, ref)["mine"] is True
    db.query(main.ConnectBlock).filter_by(blocker_email=ben.email).delete()
    db.commit()
    for ref in (in_chat, in_group, in_both):
        assert _opened(ben, ref)["shared"] is True


def test_open_stops_at_a_block_however_the_address_is_spelled(db, told):
    asha, ben, chat, _ = _both(db)
    spelled = asha.email.replace("@groups", "@Groups")
    db.query(main.User).filter_by(id=asha.id).update({"email": spelled})
    for side in ("user_a", "user_b"):
        db.query(main.ConnectMatch).filter_by(**{side: asha.email}).update(
            {side: spelled})
    db.query(main.ConnectMessage).delete()
    db.commit()
    main._TOKEN_VERSIONS.clear()
    asha = SimpleNamespace(**{**vars(asha), "email": spelled})
    to_her, _ = _sent_there(ben, chat)
    to_him, _ = _sent_there(asha, chat)
    # Stored in lower case, whoever blocks.
    stored = SimpleNamespace(email=spelled.lower())
    for blocker, blocked in ((ben, stored), (stored, ben)):
        assert _opened(asha, to_her)["shared"] is True
        assert _opened(ben, to_him)["shared"] is True
        _block(db, blocker, blocked)
        _not_found(asha, to_her)
        _not_found(ben, to_him)
        db.query(main.ConnectBlock).filter_by(
            blocker_email=blocker.email).delete()
        db.commit()
    db.query(main.ConnectMatch).filter_by(id=chat).delete()
    db.commit()


@pytest.mark.parametrize("change", ["Deleted", "Suspended", "under age"])
@pytest.mark.parametrize("where", ["chat", "group"])
def test_open_needs_the_owner_and_comes_back_with_them(anywhere, told, where,
                                                       change):
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, _ = _sent_there(asha, chat if where == "chat" else group)
    whole = _opened(ben, ref)
    db.query(main.User).filter_by(id=asha.id).update(
        {"dob": "2015-01-01"} if change == "under age" else {"status": change})
    db.commit()
    main._TOKEN_VERSIONS.clear()
    _not_found(ben, ref)
    # Their own session is ended by the routes that do these. One that was not
    # must open nothing either.
    assert _get(asha, ref).status_code == (403 if change == "under age" else 404)
    db.query(main.User).filter_by(id=asha.id).update(
        {"status": "Active", "dob": "1990-04-17"})
    db.commit()
    main._TOKEN_VERSIONS.clear()
    assert _opened(ben, ref) == whole
    # Erased for good, with the trip.
    db.query(main.SharedTripTarget).delete()
    db.query(main.SharedTrip).delete()
    db.commit()
    _not_found(ben, ref)
    _not_found(asha, ref)


@pytest.mark.parametrize("where", ["chat", "group"])
def test_open_is_not_for_an_account_that_is_not_active(anywhere, told, where):
    """A request that was on its way when the account was deleted."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, _ = _sent_there(asha, chat if where == "chat" else group)
    for status in ("Deleted", "Suspended"):
        _account(db, ben, status)
        _not_found(ben, ref)
    _account(db, ben, "Active")
    assert _opened(ben, ref)["shared"] is True


def test_open_is_for_adults_with_a_card(db, told):
    """As the rest of Connect answers them, about any trip or none."""
    asha, ben, chat, _ = _both(db)
    ref, _ = _sent_there(asha, chat)
    assert client.get(f"/api/connect/trips/{ref}").status_code == 401
    db.query(main.User).filter_by(id=ben.id).update({"dob": "2015-01-01"})
    db.commit()
    for trip in (ref, uuid.uuid4().hex):
        answer = _get(ben, trip)
        assert (answer.status_code, answer.json()) == (
            403, {"detail": main.CONNECT_ADULTS_ONLY})
    cardless = _person(db, card=False)
    assert _get(cardless, ref).content == _get(cardless, "x").content
    assert _get(cardless, ref).status_code == 404


def test_open_to_somebody_restricted_as_messages_are(db, told):
    asha, ben, chat, group = _both(db)
    ref, _ = _sent_there(asha, chat, group)
    whole = _opened(ben, ref)
    _restrict(db, ben)
    _restrict(db, asha)
    assert _opened(ben, ref) == whole
    assert _opened(asha, ref)["mine"] is True


@pytest.mark.parametrize("where", ["chat", "group"])
def test_open_ends_with_the_message_that_carries_it(anywhere, told, where):
    """...deleted by a release that sets nothing else, or expired."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat if where == "chat" else group)
    table = main.ConnectMessage if where == "chat" else main.ConnectGroupMessage
    row = db.query(table).filter_by(id=sent[where])
    for shared_trip_id in (None, 2 ** 31 - 1):
        was = db.query(table.shared_trip_id).filter_by(id=sent[where]).scalar()
        row.update({"shared_trip_id": shared_trip_id})
        db.commit()
        _not_found(ben, ref)
        row.update({"shared_trip_id": was})
        db.commit()
    assert _opened(ben, ref)["shared"] is True
    row.update({"deleted_at": NOW})
    db.commit()
    _not_found(ben, ref)
    row.delete()
    db.commit()
    _not_found(ben, ref)
    assert _opened(asha, ref)["shared"] is True


# ── Opening a trip: its spots ────────────────────────────────────────────────

def test_open_describes_its_spots_as_the_app_reads_a_place(anywhere, told):
    db = anywhere
    asha, ben, chat, _ = _both(db)
    first, second = _place(db), _place(db)
    kinds = [main.Category(name=f"{n} {uuid.uuid4().hex}", icon_name="hill",
                           points=20, large_area=True) for n in "BA"]
    _picture(db, second, place_name="Arthur's Seat", description="A hill",
             rating=4.5, num_ratings=12, seed_rating=4.0, seed_count=9,
             is_paid=True, opening_time="09:00", closing_time="17:00",
             trailheads_enabled=None)
    db.get(main.Place, second).categories = kinds
    db.commit()
    ref, _ = _sent_there(asha, chat, plan=_plan(
        "Old name", "Fairy Glen", "Old name", ids=(second, first, second)))
    try:
        spot, other = _opened(ben, ref)["places"]     # in the order they come
        db.expire_all()
        row = db.get(main.Place, second)
        assert spot == {
            "id": second, "place_name": "Arthur's Seat",
            "latitude": row.latitude, "longitude": row.longitude,
            "image_url": "/uploads/spot.jpg", "description": "A hill",
            "rating": 4.5, "num_ratings": 12, "status": "approved",
            "is_paid": True, "opening_time": "09:00", "closing_time": "17:00",
            "is_24_hours": False, "trailheads_enabled": False,
            "categories": [{
                "id": c.id, "name": c.name, "icon_name": "hill",
                "default_spending_minutes": 60, "points": 20,
                "large_area": True} for c in sorted(kinds, key=lambda c: c.id)]}
        assert (other["id"], other["categories"]) == (first, [])
        # As they are now, while the copy keeps the name it was shared with.
        assert [leg.get("name") for leg in _spots(_opened(ben, ref))] == [
            "Old name", "Fairy Glen", "Old name"]
    finally:
        db.rollback()
        db.get(main.Place, second).categories = []
        db.commit()
        db.query(main.Category).filter(
            main.Category.id.in_([c.id for c in kinds])).delete()
        db.commit()


def _spots(trip):
    return [leg for day in trip["plan"]["days"] for leg in day["legs"]
            if leg["kind"] == "spot"]


def test_open_tells_nothing_new_of_a_spot_they_may_not_see(anywhere, told):
    """It keeps what the copy holds. Pending is for whoever added it."""
    db = anywhere
    asha, ben, chat, _ = _both(db)
    spot = _place(db)
    _picture(db, spot, place_name="Live name")
    ref, _ = _sent_there(asha, chat, plan=_plan("Kept name", ids=(spot,)))
    for status, author, seen in (
            ("approved", "x@groups.test", (True, True)),
            ("pending", asha.email.upper(), (True, False)),
            ("pending", ben.email, (False, True)),
            ("pending", "", (False, False)), ("pending", None, (False, False)),
            ("rejected", ben.email, (False, False)), (None, None, (False, False))):
        _picture(db, spot, status=status, created_by=author)
        for person, sees in zip((asha, ben), seen):
            trip = _opened(person, ref)
            assert [p["place_name"] for p in trip["places"]] == ["Live name"] * sees
            assert (trip["cover_url"] is not None) is (status == "approved")
            leg, = _spots(trip)
            assert (leg["name"], leg["place_id"], leg["lat"]) == (
                "Kept name", spot, 57.5)
            if not sees:
                assert "Live name" not in str(trip) and "spot.jpg" not in str(trip)
    db.query(main.Place).filter_by(id=spot).delete()
    db.commit()
    trip = _opened(ben, ref)
    assert (trip["places"], trip["cover_url"]) == ([], None)
    assert _spots(trip)[0]["name"] == "Kept name"


def test_open_gives_a_spot_left_nameless_the_name_of_its_place(anywhere, told):
    """Its name read as rude, so the copy has none (build_copy)."""
    db = anywhere
    asha, ben, chat, _ = _both(db)
    rude, hidden = _place(db), _place(db)
    _picture(db, rude, place_name="Dickens Museum")
    _picture(db, hidden, place_name="Dickens House")
    ref, _ = _sent_there(asha, chat, plan=_plan(
        "Dickens Museum", "Dickens House", "Dickens Way", ids=(rude, hidden)))
    names = lambda: [leg.get("name") for leg in _spots(_opened(ben, ref))]
    assert names() == ["Dickens Museum", "Dickens House", None]
    _picture(db, hidden, status="rejected")
    assert names() == ["Dickens Museum", None, None]
    _picture(db, rude, place_name="")
    assert names() == [None, None, None]


def test_open_never_says_where_they_stay(anywhere, told):
    """Neither by a name looked up now nor by a number to look it up with: a
    spot without a name among others that have one would say why."""
    db = anywhere
    asha, ben, chat, _ = _both(db)
    names = ("Balmoral Clock Tower", "Calton Hill", "", "The Bálmoral Bar")
    ids = [_place(db) for _ in names]
    for place_id, name in zip(ids, names):
        _picture(db, place_id, url=f"/uploads/{place_id}.jpg",
                 place_name=name or "Balmoral Spa")
    # Not where chance put it, whose figures could read as the stay's.
    _picture(db, ids[1], url=f"/uploads/{ids[1]}.jpg", latitude=12.5,
             longitude=77.25, place_name="Calton Hill")
    # And one that is the stay itself, by where it is.
    stay = _place(db)
    _picture(db, stay, place_name="Rooms with a view")
    plan = _plan(*names, ids=ids)
    plan["days"][0]["legs"].insert(3, {
        "kind": "spot", "name": "Rooms with a view", "place_id": stay,
        "lat": 55.9528, "lon": -3.1896})
    ref, _ = _sent_there(asha, chat, plan=plan)
    for person in (asha, ben):
        trip = _opened(person, ref)
        said = json.dumps(trip, ensure_ascii=False)
        for secret in ("almoral", "Princes", "55.95", "3.189", "1.37", "09:07",
                       "Rooms"):
            assert secret not in said, secret
        assert [p["id"] for p in trip["places"]] == [ids[1]]
        assert [(leg.get("name"), leg.get("place_id")) for leg in _spots(trip)
                if leg.get("name")] == [("Calton Hill", ids[1])]
        assert not any("place_id" in leg for leg in _spots(trip)
                       if "name" not in leg)
        # Nor is the picture of one of them on the card.
        assert trip["cover_url"] == f"/uploads/{ids[1]}.jpg"
        assert _cards(person, chat)["cover_url"] == trip["cover_url"]
    # Included, all of them are there.
    ref, _ = _sent_there(asha, chat, plan=plan, include_stay=True)
    assert len(_opened(ben, ref)["places"]) == 5


def test_open_costs_the_same_for_a_hundred_spots(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)

    def cost(count):
        ids = [_place(db) for _ in range(count)]
        days = [_plan(*[f"Spot {i}" for i in ids[n:n + 50]], ids=ids[n:n + 50])
                ["days"][0] for n in range(0, max(count, 1), 50)]
        for n, day in enumerate(days):
            day["date"] = f"2027-05-{n + 1:02}"
        ref, _ = _sent_there(asha, chat, group, plan={"days": days})
        _get(ben, ref)
        assert len(_opened(ben, ref)["places"]) == count
        return _queries(db, lambda: _get(ben, ref))

    assert cost(100) == cost(1)


def test_open_asks_the_same_whoever_is_refused(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat, group)
    dee = _person(db, "Dee")
    _get(ben, ref), _get(dee, ref)

    def cost(person, trip):
        assert _get(person, trip).status_code == 404
        return _queries(db, lambda: _get(person, trip))

    usual = cost(dee, uuid.uuid4().hex)
    assert cost(dee, ref) == usual
    for kind in sent:
        _stopped(asha, ref, sent, kind)
    assert cost(ben, ref) == usual
    _block(db, ben, asha)
    assert cost(ben, ref) == usual


def test_open_reads_no_copy_for_whoever_may_not(db, told, monkeypatch):
    asha, ben, chat, _ = _both(db)
    ref, _ = _sent_there(asha, chat)
    dee, loads, read = _person(db, "Dee"), json.loads, []

    def note(text, **how):
        read.append(str(text))
        return loads(text, **how)

    monkeypatch.setattr(main.pyjson, "loads", note)
    assert _get(dee, ref).status_code == 404
    assert not any('"legs"' in text for text in read)
    assert _get(ben, ref).status_code == 200
    assert any('"legs"' in text for text in read)


def test_open_has_an_allowance(db, told, monkeypatch):
    asha, ben, chat, _ = _both(db)
    ref, _ = _sent_there(asha, chat)
    monkeypatch.setattr(main, "_TRIP_OPENS_PER_HOUR", 3)
    for trip in (ref, "made-up", ref):       # a guess counts like any other
        assert _get(ben, trip).status_code in (200, 404)
    for trip in (ref, "made-up"):
        answer = _get(ben, trip)
        assert answer.status_code == 429 and "retry-after" in answer.headers
    assert _get(asha, ref).status_code == 200


# ── Stopping ─────────────────────────────────────────────────────────────────

@pytest.mark.parametrize("where", ["chat", "group"])
def test_stop_ends_it_in_that_chat_alone(anywhere, told, where):
    db = anywhere
    asha, ben, chat, group = _both(db)
    cy = _friend(db, asha, "Cyprian")
    cys = db.query(main.func.max(main.ConnectMatch.id)).scalar()
    ref, sent = _sent_there(asha, chat, group)
    both, _ = _sent_there(asha, cys)
    here, there = (chat, group) if where == "chat" else (group, chat)
    other = "group" if where == "chat" else "chat"
    _stopped(asha, ref, sent, where)
    assert _cards(ben, there)["shared"] is True
    assert [c["shared"] for c in (_cards(p, here) for p in (asha, ben))] == [
        False, False]
    # Ben still has it in the other one, and Cy never did.
    assert _opened(ben, ref)["shared"] is True
    _not_found(cy, ref)
    _stopped(asha, ref, sent, other)
    _not_found(ben, ref)
    assert _opened(asha, ref)["mine"] is True
    assert _opened(cy, both)["shared"] is True          # another trip


def test_stop_leaves_the_other_trips_in_that_chat(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    first, second = (_sent_there(asha, chat, group) for _ in range(2))
    for kind in ("chat", "group"):
        _stopped(asha, *first, kind)
    _not_found(ben, first[0])
    assert _opened(ben, second[0])["shared"] is True
    assert len(_open(db)) == 2
    assert _delete(asha, chat, second[1]["chat"]).status_code == 200
    assert len(_open(db)) == 1


def test_stop_between_two_people_leaves_the_other_ones(anywhere, told):
    db = anywhere
    asha, ben, chat, _ = _both(db)
    cy, cys = _pair(db, asha, "Cyprian")
    answer = _shared(_share(asha, _to_chat(asha, chat), _to_chat(asha, cys)))
    ref = answer["trip"]["ref"]
    first = answer["sent"][0]["message"]["id"]
    assert _stop(asha, ref, "chat", first).status_code == 200
    _not_found(ben, ref)
    assert _opened(cy, ref)["shared"] is True


def test_stop_again_answers_the_same_and_changes_nothing(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat, group)
    target = main.SharedTripTarget
    for kind in ("chat", "group"):
        first = _stop(asha, ref, kind, sent[kind])
        db.rollback()
        when = {t.id: t.revoked_at for t in db.query(target)}
        db.query(target).filter(target.revoked_at.isnot(None)).update(
            {"revoked_at": NOW}, synchronize_session=False)
        db.commit()
        told.clear()
        again = _stop(asha, ref, kind, sent[kind])
        assert (again.status_code, again.content) == (200, first.content)
        assert told.live == []
        db.rollback()
        assert {t.revoked_at for t in db.query(target)} <= {NOW, None}
        assert any(when.values())


def test_stop_is_for_the_owner_alone(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat, group)
    theirs, others = _sent_there(ben, chat, group)
    gone = b'{"detail":"Trip not found"}'
    for person, trip, kind, number in (
            (ben, ref, "chat", sent["chat"]), (ben, ref, "group", sent["group"]),
            (_person(db, "Dee"), ref, "chat", sent["chat"]),
            (asha, uuid.uuid4().hex, "chat", sent["chat"]),
            (asha, ref, "chat", others["chat"]),
            (asha, ref, "group", others["group"]),
            (asha, theirs, "chat", others["chat"]),
            (asha, ref, "chat", 2 ** 31 - 1), (asha, ref, "chat", 0),
            (asha, ref, "chat", -1), (asha, ref, "group", 2 ** 31),
            (asha, ref, "group", 10 ** 30), (asha, ref, "both", sent["chat"]),
            (asha, "%00", "chat", sent["chat"])):
        told.clear()
        answer = _stop(person, trip, kind, number)
        if trip == "%00" and answer.status_code == 400:
            continue                         # refused before any route sees it
        assert (answer.status_code, answer.content) == (404, gone), (
            trip, kind, number)
        assert told.live == []
    assert client.delete(
        f"/api/connect/trips/{ref}/targets/chat/{sent['chat']}").status_code == 401
    db.rollback()
    assert {t.revoked_at for t in db.query(main.SharedTripTarget)} == {None}


def test_stop_takes_the_kind_of_chat_at_its_word(anywhere, told):
    """The two kinds of message are numbered apart, so both can be number 7."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, _ = _sent_there(asha, chat, group)
    same = _numbered_alike(db)
    assert _stop(asha, ref, "group", same).status_code == 200
    assert _cards(ben, group)["shared"] is False
    assert _cards(ben, chat)["shared"] is True


@pytest.mark.parametrize("why", [
    "left", "removed", "closed", "blocked", "blocked them", "restricted",
    "under age", "no card"])
def test_stop_works_though_they_can_no_longer_write_there(anywhere, told, why):
    db = anywhere
    zeb = _person(db, "Zebedee")
    asha = _friend(db, zeb, "Ashalata")
    chat = db.query(main.func.max(main.ConnectMatch.id)).scalar()
    group = _made_by(db, zeb, asha)
    ref, sent = _sent_there(asha, chat, group)
    if why == "left":
        assert _leave(asha, group).status_code == 200
    elif why == "removed":
        assert _remove(zeb, group, asha).status_code == 200
    elif why == "closed":
        assert _close(zeb, group).status_code == 200
    elif why == "blocked":
        _block(db, zeb, asha)
    elif why == "blocked them":
        _block(db, asha, zeb)
    elif why == "restricted":
        _restrict(db, asha)
    elif why == "under age":
        db.query(main.User).filter_by(id=asha.id).update({"dob": "2015-01-01"})
    else:
        db.query(main.ConnectProfile).filter_by(user_id=asha.id).delete()
    db.commit()
    for kind in ("chat", "group"):
        _stopped(asha, ref, sent, kind)
    db.rollback()
    assert all(t.revoked_at for t in db.query(main.SharedTripTarget))
    _not_found(zeb, ref)


def test_stop_tells_open_phones_in_a_group(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    cy = _friend(db, asha, "Cyprian")
    assert _send_invites(asha, group, [cy]).status_code == 200
    assert _answer(cy, group, "accept").status_code == 200
    ref, sent = _sent_there(asha, chat, group)
    _block(db, cy, asha)
    told.clear()
    _stopped(asha, ref, sent, "group")
    assert {e["type"] for _, e in told.live} == {"group_message_changed"}
    heard = {who: e["message"] for who, e in told.live}
    assert sorted(heard) == _of(asha, ben, cy)
    assert heard[ben.email]["trip"] == {**NOT_SHARED, "mine": False}
    assert heard[asha.email]["trip"] == {**NOT_SHARED, "mine": True}
    assert "trip" not in heard[cy.email] and heard[cy.email]["hidden"] is True
    assert told.pushes == []
    # The words of the message stay, as in any chat it is read in.
    assert heard[ben.email]["text"] == _chat(ben, group)[-1]["text"] is not None


def _give_capitals(db, person, chat):
    """As an old account can have in its address, its chat's row with it."""
    was, person.email = person.email, person.email.replace("groups", "Groups")
    db.query(main.User).filter_by(id=person.id).update({"email": person.email})
    db.query(main.ConnectProfile).filter_by(user_email=was).update(
        {"user_email": person.email})
    for side in ("user_a", "user_b"):
        db.query(main.ConnectMatch).filter(
            main.ConnectMatch.id == chat,
            getattr(main.ConnectMatch, side) == was).update({side: person.email})
    db.commit()


@pytest.mark.parametrize("address", ["lower case", "with capitals"])
def test_stop_tells_the_other_person_in_a_chat(anywhere, told, monkeypatch,
                                               address):
    """Which message to read again and no more, once it is stopped there: their
    phone asks at once."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat, group)
    if address == "with capitals":
        _give_capitals(db, asha, chat)
    bells = db.query(main.ConnectNotification).count()
    tell, stopped = main._chat_notify_changed, []

    def look(*args):
        with main.sessionmaker(bind=db.get_bind())() as other:
            stopped.append(other.query(main.SharedTripTarget).filter_by(
                message_id=sent["chat"], match_id=chat).one().revoked_at)
        tell(*args)

    monkeypatch.setattr(main, "_chat_notify_changed", look)
    told.clear()
    _stopped(asha, ref, sent, "chat")
    assert len(stopped) == 1 and stopped[0]
    assert told.live == [(ben.email, {"type": "message_changed",
                                      "match_id": chat,
                                      "message_id": sent["chat"]})]
    assert told.pushes == []
    db.rollback()
    assert db.query(main.ConnectNotification).count() == bells
    assert _cards(ben, chat)["shared"] is False
    told.clear()
    _stopped(asha, ref, sent, "chat")                    # it is, already
    assert told.live == []


@pytest.mark.parametrize("blocker", ["whoever stops it", "the other person"])
def test_stop_tells_nobody_across_a_block(anywhere, told, blocker):
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat, group)
    _block(db, *((asha, ben) if blocker == "whoever stops it" else (ben, asha)))
    told.clear()
    _stopped(asha, ref, sent, "chat")
    assert told.live == []
    db.rollback()
    assert len(_open(db)) == 1                           # the group's


@pytest.mark.parametrize("breaks", ["_match_or_403", "push"])
def test_stop_stands_though_nobody_could_be_told(anywhere, told, monkeypatch,
                                                 caplog, breaks):
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat, group)

    def fail(*args):
        raise RuntimeError(ben.email)

    monkeypatch.setattr(main._connect_ws if breaks == "push" else main, breaks,
                        fail)
    _stopped(asha, ref, sent, "chat")
    db.rollback()
    assert len(_open(db)) == 1
    assert "change not told: RuntimeError" in caplog.text
    assert ben.email not in caplog.text


# ── Stopping: the message is deleted ─────────────────────────────────────────

def _delete(person, chat, message_id):
    path = (f"chat/{chat}/messages/{message_id}?email={person.email}"
            if isinstance(chat, int) else f"groups/{chat.ref}/messages/{message_id}")
    return client.delete(f"/api/connect/{path}", headers=_headers(person))


@pytest.mark.parametrize("where", ["chat", "group", "group by an admin"])
def test_stop_comes_with_deleting_the_message(anywhere, told, where):
    db = anywhere
    zeb = _person(db, "Zebedee")
    asha = _friend(db, zeb, "Ashalata")
    chat = db.query(main.func.max(main.ConnectMatch.id)).scalar()
    group = _made_by(db, zeb, asha)
    ref, sent = _sent_there(asha, chat, group)
    kind = "chat" if where == "chat" else "group"
    column = getattr(main.SharedTripTarget,
                     "match_id" if kind == "chat" else "group_id")
    commits = []

    def note(connection):
        commits.append(connection.exec_driver_sql(
            "SELECT count(*) FROM shared_trip_targets "
            "WHERE revoked_at IS NOT NULL").scalar())

    event.listen(db.get_bind(), "commit", note)
    told.clear()
    try:
        answer = _delete(zeb if "admin" in where else asha,
                         chat if kind == "chat" else group, sent[kind])
    finally:
        event.remove(db.get_bind(), "commit", note)
    assert answer.json() == ({"status": "ok"} if kind == "chat" else {"ok": True})
    assert commits[0] == 1                   # with the message, not after it
    db.rollback()
    assert {bool(t.revoked_at) for t in db.query(main.SharedTripTarget).filter(
        column.isnot(None))} == {True}
    assert _opened(zeb, ref)["shared"] is True           # by the other chat
    other = "group" if kind == "chat" else "chat"
    _stopped(asha, ref, sent, other)
    _not_found(zeb, ref)
    told.clear()
    _stopped(asha, ref, sent, kind)                      # it is, already
    assert told.live == []


def test_stop_costs_an_ordinary_message_nothing_when_deleted(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat, group)
    seen = []

    def note(conn, cursor, statement, *rest):
        seen.append(statement)

    for where in (chat, group):
        said = _sent(_say(asha, _target_in(asha, where)))["id"]
        event.listen(db.get_bind(), "before_cursor_execute", note)
        try:
            assert _delete(asha, where, said).status_code == 200
        finally:
            event.remove(db.get_bind(), "before_cursor_execute", note)
    assert seen and not any("shared_trip_targets" in s for s in seen)
    db.rollback()
    assert {t.revoked_at for t in db.query(main.SharedTripTarget)} == {None}


# ── Opening and stopping at once ─────────────────────────────────────────────

def _after_the_look(db, monkeypatch, change):
    """Have `change` happen, committed, once a request to open a trip has seen
    that it may be read and before the trip itself is."""
    look = main._trip_can_be_read

    def look_then_change(*args):
        found = look(*args)
        change()
        return found

    monkeypatch.setattr(main, "_trip_can_be_read", look_then_change)


@pg_only
def test_open_while_it_is_stopped_is_whole_or_not_found(PG, told, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben, chat, group = _both(db)
        try:
            answers = []
            for _ in range(8):
                ref, sent = _sent_there(asha, chat)
                whole = _get(ben, ref).content
                with ThreadPoolExecutor(4) as pool:
                    opens = [pool.submit(_get, ben, ref) for _ in range(3)]
                    stop = pool.submit(_stop, asha, ref, "chat", sent["chat"])
                    assert stop.result(60).status_code == 200
                    answers += [(o.result(60), whole) for o in opens]
                _not_found(ben, ref)
            for answer, whole in answers:
                assert (answer.status_code, answer.content) in (
                    (200, whole), (404, b'{"detail":"Trip not found"}'))

            # Not saved yet: nobody waits for it, and it is as it was.
            ref, sent = _sent_there(asha, chat)
            whole = _get(ben, ref).content
            with PG() as stopping:
                assert main._stop_trip(stopping, main.SharedTripTarget.match_id,
                                       chat, sent["chat"])
                assert _get(ben, ref).content == whole
                stopping.commit()
            _not_found(ben, ref)

            # In between the two looks: it was still shared when they asked.
            ref, sent = _sent_there(asha, chat)
            whole = _get(ben, ref).content
            with monkeypatch.context() as between:
                _after_the_look(db, between, lambda: _stop(
                    asha, ref, "chat", sent["chat"]))
                assert _get(ben, ref).content == whole
            _not_found(ben, ref)

            # Whoever shared it goes in between: then there is nothing to give.
            ref, _ = _sent_there(asha, chat)
            with monkeypatch.context() as between:
                _after_the_look(db, between, lambda: _account(
                    db, asha, "Deleted"))
                assert _get(ben, ref).status_code == 404
        finally:
            _clean(db)


# ── Reporting a message that carries a trip ──────────────────────────────────

def _complain(person, chat, message_id, words="Shared a trip", **body):
    """Report a message, as this person's phone does in that kind of chat. A
    one-to-one chat is sent the words that were on the screen."""
    if not isinstance(chat, int):
        return _report(person, chat, message_id, **body)
    return client.post("/api/connect/report-message", headers=_headers(person),
                       json={"reporter_email": person.email, "match_id": chat,
                             "reason": "Harassment", "message_text": words,
                             "message_id": message_id, **body})


def _received(answer):
    assert (answer.status_code, answer.json()) == (
        200, {"status": "received"}), answer.text


def _held(db, person):
    """[(kind, words, when)] of everything this person's reports hold."""
    return [e for r in _reports(db, person) for e in _evidence(db, r)]


def _trip_held(db, person):
    return [(words, when) for kind, words, when in _held(db, person)
            if kind == "shared_trip"]


def _when(db, chat, message_id):
    table = main.ConnectMessage if isinstance(chat, int) else main.ConnectGroupMessage
    db.rollback()
    return db.query(table.created_at).filter_by(id=message_id).scalar()


@pytest.mark.parametrize("where", ["chat", "group"])
@pytest.mark.parametrize("stopped", [False, True])
def test_report_holds_what_the_trip_said(anywhere, told, caplog, where, stopped):
    """...from the copy itself, so a sender who stops sharing it before anybody
    has complained does not get away with it."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    here = chat if where == "chat" else group
    ref, sent = _sent_there(
        asha, chat, group, title="Rude title", include_stay=True,
        plan=_plan("Grim Glen", "Calton Hill", "Grim Glen", theme="Nasty theme"))
    if stopped:
        _stopped(asha, ref, sent, where)
    with caplog.at_level("DEBUG"):
        _received(_complain(ben, here, sent[where]))
    (report,) = _reports(db, ben)
    at = _when(db, here, sent[where])
    trip = ("shared_trip", "Title: Rude title\nDestination: Edinburgh\n"
            "Day: Nasty theme\nSpot: Grim Glen\nSpot: Calton Hill", at)
    words = (("quote", "Shared a trip", None) if where == "chat"
             else ("group_message", "Shared a trip", at))
    assert _evidence(db, report) == [words, trip]
    assert (report.reported_email, report.evidence_verified) == (
        asha.email, False)

    # Nowhere else, and nobody can read it there without opening it.
    for column in main.SafetyReport.__table__.columns:
        assert "Grim" not in str(getattr(report, column.name))
    for row in db.query(main.SafetyEvidence).filter_by(report_id=report.id):
        assert "Grim" not in row.wrapped
    for entry in db.query(main.AuditLog):
        assert "Grim" not in f"{entry.target} {entry.detail}"
    assert "Grim" not in caplog.text and "Rude title" not in caplog.text

    # The message goes, and then the trip: the report keeps what it has.
    assert _delete(asha, here, sent[where]).status_code == 200
    db.query(main.SharedTripTarget).delete()
    db.query(main.SharedTrip).delete()
    db.commit()
    assert _held(db, ben) == [words, trip]


def test_report_holds_every_name_the_sender_could_have_typed(db, told):
    """A threat can stand where lunch does. Not where they stay, nor the way
    there, which names it."""
    asha, ben, chat, _ = _both(db)
    plan = _plan("Calton Hill", theme="Old Town")
    legs = plan["days"][0]["legs"]
    legs[3:3] = [{"kind": kind, "name": f"Rude {kind}"}
                 for kind in ("meal", "break", "free")]
    plan["days"].append({"date": "2027-05-02", "theme": "Old Town", "legs": []})
    _, sent = _sent_there(asha, chat, plan=plan, include_stay=True)
    _received(_complain(ben, chat, sent["chat"]))
    [(words, _)] = _trip_held(db, ben)
    assert words.split("\n")[2:] == [
        "Day: Old Town", "Spot: Calton Hill", "Stop: Rude meal",
        "Stop: Rude break", "Stop: Rude free"]
    assert "Balmoral" not in words


def test_report_of_a_deleted_message_follows_the_rule_of_that_chat(anywhere,
                                                                   told):
    """One to one, the words on the reporter's screen still count after the
    message was taken back, and so does the trip. A group's message is gone."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat, group)
    for here in (chat, group):
        assert _delete(asha, here, sent[
            "chat" if here == chat else "group"]).status_code == 200
    assert _complain(ben, group, sent["group"]).status_code == 404
    assert _held(db, ben) == []
    _received(_complain(ben, chat, sent["chat"]))
    assert [kind for kind, *_ in _held(db, ben)] == ["quote", "shared_trip"]


@pytest.mark.parametrize("where", ["chat", "group"])
def test_report_sent_again_holds_the_trip_once_and_another_trip_too(
        anywhere, told, where):
    db = anywhere
    asha, ben, chat, group = _both(db)
    here = chat if where == "chat" else group
    _, first = _sent_there(asha, here, title="One")
    _, second = _sent_there(asha, here, title="Two")
    for sent in (first, first, second, second, first):
        _received(_complain(ben, here, sent[where]))
    assert len(_reports(db, ben)) == 1
    assert [words.split("\n")[0] for words, _ in _trip_held(db, ben)] == [
        "Title: One", "Title: Two"]


def test_report_begins_another_when_the_trip_would_not_fit(db, told):
    asha, ben, _, group = _both(db)
    first, second = (_shared(_share(asha, _to_group(asha, group, words)))["sent"][
        0]["message"]["id"] for words in ("One trip", "Another"))
    _received(_complain(ben, group, first))
    db.query(main.SafetyReport).update(
        {"evidence_count": main.EVIDENCE_PER_REPORT_CAP - 1})
    db.commit()
    _received(_complain(ben, group, second))
    db.rollback()
    full, new = _reports(db, ben)
    assert full.evidence_count == main.EVIDENCE_PER_REPORT_CAP - 1
    assert [kind for kind, *_ in _evidence(db, new)] == [
        "group_message", "shared_trip"]


def test_report_begins_another_in_a_chat_too(db, told):
    """The quote alone would fit, and the trip would be lost without a word."""
    asha, ben, chat, _ = _both(db)
    _, first = _sent_there(asha, chat, title="One")
    _, second = _sent_there(asha, chat, title="Two")
    _received(_complain(ben, chat, first["chat"]))
    db.query(main.SafetyReport).update(
        {"evidence_count": main.EVIDENCE_PER_REPORT_CAP - 1})
    db.commit()
    _received(_complain(ben, chat, second["chat"]))
    db.rollback()
    full, new = _reports(db, ben)
    assert full.evidence_count == main.EVIDENCE_PER_REPORT_CAP - 1
    assert [kind for kind, *_ in _evidence(db, new)] == ["quote", "shared_trip"]


def test_report_holds_the_same_trip_for_each_time_it_was_sent(db, told):
    asha, ben, chat, _ = _both(db)
    both = [_sent_there(asha, chat)[1]["chat"] for _ in range(2)]
    db.query(main.ConnectMessage).filter_by(id=both[0]).update(
        {"created_at": "2026-12-01 10:00:00"})
    db.commit()
    for message_id in both:
        _received(_complain(ben, chat, message_id))
    (one, then), (other, later) = _trip_held(db, ben)
    assert one == other and then != later


def test_report_holds_a_very_long_trip_in_short(db, told):
    asha, ben, chat, _ = _both(db)
    leg = {"kind": "spot", "lat": 57.5, "lon": -6.2}
    plan = {"days": [{"legs": [{**leg, "name": f"Spot {day}-{n} " + "é" * 60}
                               for n in range(30)]} for day in range(30)]}
    _, sent = _sent_there(asha, chat, plan=plan, destination=None)
    _received(_complain(ben, chat, sent["chat"]))
    [(words, _)] = _trip_held(db, ben)
    lines = words.split("\n")
    named = [line for line in lines if line.startswith("Spot: Spot ")]
    assert lines[0] == "Title: Spring in Edinburgh" and "Destination" not in words
    assert lines[1:-1] == named and len(named) > 20
    assert lines[-1] == f"and {900 - len(named)} more"
    assert len(words) <= main._TRIP_EVIDENCE_MAX


def test_report_holds_no_trip_the_reporter_was_not_sent(anywhere, told):
    """The answer is the same, and so is what the report holds without it."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    cy, cys = _pair(db, asha, "Cyprian")
    _, sent = _sent_there(asha, chat, group)
    _, elsewhere = _sent_there(asha, cys)
    _, own = _sent_there(ben, chat)
    plain = _sent(_say(asha, _to_chat(asha, chat, "hello")))["id"]
    numbers = [elsewhere["chat"], own["chat"], plain, None, 0, -1, 2 ** 31,
               10 ** 30]
    for number in numbers:
        _received(_complain(ben, chat, number))
    assert _held(db, ben) == [("quote", "Shared a trip", None)] * len(numbers)

    # A group's message has a number of its own, which is nobody's in the chat.
    row = db.query(main.ConnectGroupMessage).filter_by(id=sent["group"])
    row.update({"id": 2 ** 30})
    db.query(main.SharedTripTarget).filter_by(group_id=group.id).update(
        {"message_id": 2 ** 30})
    db.commit()
    _received(_complain(ben, chat, 2 ** 30))
    # Nor does somebody who came later get at what was shared before.
    assert _send_invites(asha, group, [cy]).status_code == 200
    assert _answer(cy, group, "accept").status_code == 200
    db.query(main.ConnectGroupMember).filter_by(
        group_id=group.id, user_id=cy.id).update({"first_message_id": 2 ** 30 + 1})
    db.commit()
    assert _complain(cy, group, 2 ** 30).status_code == 404
    assert _complain(cy, chat, sent["chat"]).status_code == 403
    assert _trip_held(db, ben) == _held(db, cy) == []


def test_report_from_an_installed_app_is_as_it_was(db, told):
    asha, ben, chat, _ = _both(db)
    _sent_there(asha, chat)
    _received(client.post(
        "/api/connect/report-message", headers=_headers(ben), json={
            "reporter_email": ben.email, "match_id": chat, "reason": "Spam",
            "message_text": "Shared a trip: Edinburgh, 1 day."}))
    assert _held(db, ben) == [
        ("quote", "Shared a trip: Edinburgh, 1 day.", None)]


# ── When what a trip was shared by, or to, is erased ─────────────────────────

def _loose(db):
    """Everything about trips that names something no longer there."""
    db.rollback()
    trip, target = main.SharedTrip, main.SharedTripTarget
    said, line = main.ConnectGroupMessage, main.ConnectMessage
    # Of somebody who is still here, a message may outlive the trip it carried.
    there = {name: {i for (i,) in db.query(table.id)} for name, table in (
        ("trip", trip), ("chat", main.ConnectMatch), ("line", line),
        ("group", main.ConnectGroup), ("said", said), ("user", main.User))}
    targets = db.query(target).all()
    return (
        [("no trip", t.id) for t in targets
         if t.shared_trip_id not in there["trip"]]
        + [("no chat", t.id) for t in targets if t.match_id is not None and not (
            t.match_id in there["chat"] and t.message_id in there["line"])]
        + [("no group", t.id) for t in targets if t.group_id is not None and not (
            t.group_id in there["group"] and t.message_id in there["said"])]
        + [("no owner", t.id) for t in db.query(trip.id, trip.owner_id)
           if t.owner_id not in there["user"]]
        + [("sent nowhere", i) for i in there["trip"]
           - {t.shared_trip_id for t in targets}]
        + [("message of a trip gone", m.id) for m in db.query(
            said.id, said.shared_trip_id).filter(
                said.shared_trip_id.isnot(None), said.sender_id.is_(None))
           if m.shared_trip_id not in there["trip"]])


def _trip_refs(db):
    db.rollback()
    return {ref for (ref,) in db.query(main.SharedTrip.ref)}


def _erased(db, person):
    _ask_deletion_of(db, person)
    return _erase(db, person)


def _trip_counts(counts):
    return {k: n for k, n in counts.items() if "shared" in k}


def _group_said(db, group):
    """The messages people wrote in a group, column by column."""
    db.rollback()
    table = main.ConnectGroupMessage.__table__
    return {m["id"]: dict(m) for m in db.execute(table.select().where(
        table.c.group_id == group.id, table.c.kind == "text")).mappings()}


def test_erase_of_the_sender_takes_their_trips_from_every_chat(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    cy = _friend(db, ben, "Cyprian")
    bens = _made_by(db, ben, cy)
    kept = [_sent_there(ben, group)[0], _sent_there(ben, bens)[0]]
    ref, sent = _sent_there(asha, chat, group)
    stopped, there = _sent_there(asha, group)
    _stopped(asha, stopped, there, "group")
    _, taken_back = _sent_there(asha, group)
    assert _delete(asha, group, taken_back["group"]).status_code == 200
    answer = _sent(_send(ben, group, _to_group(ben, group, "nice")["text"], 1,
                         reply_to_id=sent["group"]))
    before = _group_said(db, group)
    copies = dict(db.query(main.SharedTrip.ref, main.SharedTrip.copy_json).filter(
        main.SharedTrip.ref.in_(kept)))

    counts = _erased(db, asha)

    assert _trip_counts(counts) == {"shared_trips": 3, "shared_trip_targets": 4}
    assert _trip_refs(db) == set(kept) and _loose(db) == []
    assert dict(db.query(main.SharedTrip.ref, main.SharedTrip.copy_json)) == copies
    after = _group_said(db, group)
    # What Ben wrote is as it was, to the column, and what he answered is there.
    assert {i: m for i, m in after.items() if m["sender_id"] == ben.id} == {
        i: m for i, m in before.items() if m["sender_id"] == ben.id}
    assert after[answer["id"]]["reply_to_id"] == sent["group"]
    hers = [m for m in after.values() if m["sender_id"] is None]
    assert len(hers) == 3
    assert {(m["shared_trip_id"], m["text"], bool(m["deleted_at"]))
            for m in hers} == {(None, None, True)}
    shown = {m["id"]: m for m in _chat(ben, group)}
    assert "trip" not in shown[sent["group"]]
    for person, trip in ((ben, kept[0]), (cy, kept[1])):
        assert _opened(person, trip)["shared"] is True
    _not_found(ben, ref)


def test_erase_of_a_recipient_takes_the_chat_and_leaves_the_rest(anywhere, told):
    db = anywhere
    asha, ben, chat, group = _both(db)
    cy, cys = _pair(db, asha, "Cyprian")
    only_there, _ = _sent_there(asha, chat)
    both, _ = _sent_there(asha, chat, cys, group)
    by_ben, _ = _sent_there(ben, chat)
    counts = _erased(db, ben)
    # Three were in that chat. The trip that went to other chats too stays.
    assert _trip_counts(counts) == {"shared_trips": 2, "shared_trip_targets": 3}
    assert _trip_refs(db) == {both} and _loose(db) == []
    assert db.query(main.SharedTripTarget).count() == 2
    assert _opened(cy, both)["shared"] is True
    assert _cards(asha, group)["shared"] is True


def test_erase_of_somebody_who_never_shared_counts_nothing(db, told):
    asha, ben, chat, group = _both(db)
    cy = _friend(db, asha, "Cyprian")
    ref, _ = _sent_there(asha, chat, group)
    assert _trip_counts(_erased(db, cy)) == {}
    assert _trip_refs(db) == {ref} and _loose(db) == []


def test_trip_in_a_chat_that_was_kept_opens_for_its_owner_alone(anywhere, told):
    """Whoever left can no longer read a chat where somebody else's trip is, so
    its card must not say that it opens."""
    db = anywhere
    asha, ben, _, group = _both(db)
    hers, _ = _sent_there(asha, group)
    his, _ = _sent_there(ben, group)
    assert _leave(ben, group).status_code == 200
    cards = [m["trip"] for m in _page(ben, group)["messages"] if "trip" in m]
    assert cards == [{**main._trip_card(), "mine": False},
                     {**cards[1], "ref": his, "shared": True, "mine": True}]
    _not_found(ben, hers)
    assert _opened(ben, his)["shared"] is True


@pytest.mark.parametrize("how", ["left", "closed", "account"])
def test_erase_of_a_group_takes_its_trips(anywhere, told, how):
    db = anywhere
    asha, ben, chat, group = _both(db)
    only_there, _ = _sent_there(asha, group)
    both, _ = _sent_there(asha, chat, group)
    theirs, _ = _sent_there(ben, group)
    if how == "closed":
        assert _close(asha, group).status_code == 200
        _closed_for(db, group, days=31)
        assert main.erase_closed_groups(db) == 1
    else:
        assert _leave(ben, group).status_code == 200
        if how == "left":
            assert _leave(asha, group).status_code == 200
        else:
            _erased(db, asha)
        # Ben kept the chat, and may still open what he shared in it.
        assert _opened(ben, theirs)["shared"] is True
        _emptied_for(db, group, days=31)
        assert main.erase_closed_groups(db) == 1
    assert db.query(main.ConnectGroup).filter_by(id=group.id).count() == 0
    assert _loose(db) == []
    assert _trip_refs(db) == (set() if how == "account" else {both})
    if how != "account":
        assert _opened(ben, both)["shared"] is True


def test_delete_and_restore_change_no_trip(anywhere, told):
    """Nor does an erasure that is held for a person to look at."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    ref, sent = _sent_there(asha, chat, group)
    tables = [t.__table__ for t in (main.SharedTrip, main.SharedTripTarget,
                                    main.ConnectMessage)]

    def everything():
        db.rollback()
        return ([db.execute(t.select()).all() for t in tables],
                _group_said(db, group))

    before = everything()
    _ask_deletion_of(db, asha)
    main._TOKEN_VERSIONS.clear()
    assert everything() == before
    _not_found(ben, ref)

    record = _record(db, asha)
    record.restore_until = "2020-01-01T00:00:00+00:00"
    record.held_reason = "somebody has to look at it"
    db.commit()
    assert main._erase_deleted_account(db, record, asha.id, via="test") is None
    assert everything() == before

    record = _record(db, asha)
    record.restore_until, record.held_reason = "2999-01-01T00:00:00+00:00", None
    db.commit()
    user = db.query(main.User).filter_by(id=asha.id).one()
    assert main._reactivate_on_signin(db, user) == "restored"
    assert everything() == before
    assert _opened(ben, ref)["shared"] is True


def test_erase_writes_nothing_of_a_trip_into_the_five_year_record(db, told):
    asha, ben, chat, group = _both(db)
    ref, _ = _sent_there(asha, chat, group, title="Quite a title")
    trip = db.query(main.SharedTrip).one()
    client_id = trip.client_id
    _erased(db, asha)
    table = main.DeletedAccount.__table__
    (row,) = db.execute(table.select().where(
        table.c.user_id == asha.id)).mappings()
    kept = " ".join(map(str, row.values()))
    for words in (ref, client_id, "Quite a title", "Edinburgh", "Calton"):
        assert words not in kept


def test_erase_takes_its_rows_in_the_order_everything_else_does(anywhere, told):
    """Likes, messages, targets, trips, chats: a request that takes two of these
    the other way round could wait for the erasure while that waits for it."""
    db = anywhere
    asha, ben, chat, group = _both(db)
    _sent_there(asha, chat, group)
    written = []

    def note(conn, cursor, statement, *rest):
        words = statement.split()
        if words[0] == "DELETE":
            written.append(words[2])

    event.listen(db.get_bind(), "before_cursor_execute", note)
    try:
        _erased(db, ben)
    finally:
        event.remove(db.get_bind(), "before_cursor_execute", note)
    mine = [t for t in written if t in (
        "connect_message_likes", "connect_messages", "shared_trip_targets",
        "shared_trips", "connect_matches")]
    assert list(dict.fromkeys(mine)) == [
        "connect_message_likes", "connect_messages", "shared_trip_targets",
        "shared_trips", "connect_matches"]


# ── The daily sweep of trips that are shared nowhere ─────────────────────────

def _ago(**time):
    return (datetime.now() - timedelta(**time)).strftime("%Y-%m-%d %H:%M:%S")


def _stopped_ago(db, ref, kind=None, **time):
    """Make it look as if sharing this trip was stopped then."""
    target = main.SharedTripTarget
    trip = db.query(main.SharedTrip.id).filter_by(ref=ref).scalar()
    q = db.query(target).filter(target.shared_trip_id == trip)
    if kind:
        q = q.filter((target.match_id if kind == "chat"
                      else target.group_id).isnot(None))
    q.update({"revoked_at": _ago(**time)}, synchronize_session=False)
    db.commit()


def test_sweep_erases_what_is_shared_nowhere(anywhere, told, monkeypatch):
    db = anywhere
    asha, ben, chat, group = _both(db)
    names = ("shared", "half", "recent", "old", "older", "nowhere")
    refs = {n: _sent_there(asha, chat, group, title=n)[0] for n in names}
    _stopped_ago(db, refs["half"], "chat", days=90)
    _stopped_ago(db, refs["recent"], days=90)
    _stopped_ago(db, refs["recent"], "group", days=29, hours=23)
    _stopped_ago(db, refs["old"], days=30, minutes=1)
    _stopped_ago(db, refs["older"], days=400)
    # As two erasures at once can leave it, neither seeing what the other did.
    nowhere = db.query(main.SharedTrip.id).filter_by(ref=refs["nowhere"]).scalar()
    db.query(main.SharedTripTarget).filter_by(shared_trip_id=nowhere).delete()
    db.commit()
    monkeypatch.setattr(main, "_TRIPS_AT_ONCE", 2)
    with main.SessionLocal() as session:
        result = main.run_deletion_maintenance(session)
    assert result["shared_trips_erased"] == 3
    assert _trip_refs(db) == {refs[n] for n in ("shared", "half", "recent")}
    assert db.query(main.SharedTripTarget).count() == 6
    with main.SessionLocal() as session:
        assert main.erase_unshared_trips(session) == 0
    # The messages are still there, and say what they said since the stop.
    cards = {(m["trip"]["shared"], m["trip"]["title"]) for m in _chat(ben, group)
             if "trip" in m}
    assert cards == {(True, "shared"), (True, "half"), (False, None)}
    assert _opened(ben, refs["half"])["shared"] is True


def test_sweep_goes_on_after_one_that_fails(db, told, monkeypatch):
    asha, ben, chat, _ = _both(db)
    refs = [_sent_there(asha, chat)[0] for _ in range(3)]
    for ref in refs:
        _stopped_ago(db, ref, days=31)
    ids = [db.query(main.SharedTrip.id).filter_by(ref=r).scalar() for r in refs]
    erase = main._erase_unshared_trip

    def fails_for_one(session, trip_id):
        if trip_id == ids[1]:
            raise RuntimeError("no connection")
        return erase(session, trip_id)

    monkeypatch.setattr(main, "_erase_unshared_trip", fails_for_one)
    with main.SessionLocal() as session:
        assert main.erase_unshared_trips(session) == 2
    assert _trip_refs(db) == {refs[1]}
    monkeypatch.setattr(main, "_erase_unshared_trip", erase)
    with main.SessionLocal() as session:
        assert main.erase_unshared_trips(session) == 1
    assert _loose(db) == [] and _trip_refs(db) == set()


@pg_only
def test_sweep_waits_for_nobody(PG, told, monkeypatch):
    """An erasure takes the targets of a trip one chat after the other. Were the
    sweep to wait for one while it holds another, neither could go on."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben, chat, group = _both(db)
        ref, _ = _sent_there(asha, chat, group)
        _stopped_ago(db, ref, days=31)
        target = main.SharedTripTarget

        def sweep():
            with PG() as mine:
                return main.erase_unshared_trips(mine)

        with ThreadPoolExecutor(1) as pool, PG() as erasing:
            erasing.query(target).filter(target.match_id == chat).delete()
            assert pool.submit(sweep).result(20) == 0
            # Nor is anything of it held for the erasure to wait for.
            erasing.execute(main.text("SET LOCAL lock_timeout = '3s'"))
            erasing.query(target).filter(target.group_id == group.id).delete()
            erasing.commit()
        assert sweep() == 1
        assert _trip_refs(db) == set() and _loose(db) == []
        _clean(db)


@pg_only
def test_sweep_of_trips_reads_no_table_from_end_to_end(PG):
    with PG() as session:
        run = lambda sql: session.execute(main.text(sql))  # noqa: E731
        run("INSERT INTO users (user_name, email, status) VALUES"
            " ('many', 'many@trips.test', 'Active')")
        run("INSERT INTO connect_groups (ref, key_version) VALUES ('many', 1)")
        run("INSERT INTO shared_trips (ref, client_id, owner_id, title, days,"
            " copy_json) SELECT 'many' || n, n, u.id, 'A trip', 1,"
            " repeat('copy ', 100) FROM generate_series(1, 20000) n, users u"
            " WHERE u.email = 'many@trips.test'")
        run("INSERT INTO shared_trip_targets (shared_trip_id, group_id,"
            " message_id) SELECT t.id, g.id, t.id FROM shared_trips t,"
            " connect_groups g WHERE g.ref = 'many'")
        run("INSERT INTO shared_trip_links (shared_trip_id, token, created_at,"
            " expires_at) SELECT id, 'many' || id, '2020-01-01 00:00:00',"
            " '2020-01-31 00:00:00' FROM shared_trips WHERE ref LIKE 'many%'")
        for table in ("shared_trips", "shared_trip_targets",
                      "shared_trip_links"):
            run(f"ANALYZE {table}")
        first = run("SELECT min(id) FROM shared_trips").scalar()
        asked = main._unshared_trips(session, first, _ago(days=30)).statement
        plan = "\n".join(run("EXPLAIN " + str(asked.compile(
            session.get_bind(), compile_kwargs={"literal_binds": True})))
            .scalars())
        session.rollback()
    assert "Seq Scan" not in plan, plan


# ── Sharing while something is erased ────────────────────────────────────────

@pg_only
@pytest.mark.parametrize("what, first", [
    ("recipient", "share"), ("recipient", "erase"),
    # Once the account is deleted a share of its own is refused unasked, so
    # there is nothing for it to wait for.
    ("sender", "share"),
    ("last to leave", "share"), ("last to leave", "erase"),
    # Nor is anything sent to a group that is closed.
    ("closed group", "share")])
def test_share_racing_each_kind_of_erasure_leaves_nothing_over(
        PG, told, monkeypatch, what, first):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben, chat, group = _both(db)
        _, cys = _pair(db, asha, "Cyprian")
        if what == "last to leave":
            assert _leave(ben, group).status_code == 200
        targets = [_target_in(asha, c) for c in (group, cys, chat)]

        def share():
            return _share(asha, *targets).status_code

        def erase():
            with PG() as mine:
                if what == "last to leave":
                    return _leave(asha, group).status_code
                if what == "closed group":
                    assert _close(asha, group).status_code == 200
                    _closed_for(mine, group, days=31)
                    return main.erase_closed_groups(mine)
                who = asha if what == "sender" else ben
                main._soft_delete_account(mine, mine.query(main.User).filter_by(
                    id=who.id).one())
                return main.purge_personal_data(mine, who.email, who.id)["users"]

        if first == "share":
            shared, erased = _one_after_the_other(PG, monkeypatch, share, erase)
        else:
            erased, shared = _one_after_the_other(PG, monkeypatch, erase, share)
        assert erased in (1, 200)
        # Refused for the group: it is gone, or its key is no longer that one.
        assert shared in ((200,) if first == "share" else (404, 409))
        assert _loose(db) == []
        db.rollback()
        # What went to the chat that is still there, if anything did.
        assert db.query(main.SharedTripTarget).count() == {
            # Whoever left last keeps the chat, and the trip in it.
            ("recipient", "share"): 2, ("last to leave", "share"): 3,
            ("closed group", "share"): 2}.get((what, first), 0)
        _clean(db)


@pg_only
def test_share_stop_sweep_and_erase_all_at_once(PG, told, monkeypatch):
    """Nobody ends up waiting for each other, and nothing is left over but what
    two erasures did not see of each other, which the next sweep takes."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    monkeypatch.setattr(main, "_TRIP_SHARES_PER_HOUR", 10_000)
    monkeypatch.setattr(main, "_TRIP_SHARES_PER_DAY", 10_000)
    with PG() as db:
        for _ in range(3):
            asha, ben, chat, group = _both(db)
            cy, cys = _pair(db, asha, "Cyprian")
            theirs = _match(db, ben, cy)
            assert _send_invites(asha, group, [cy]).status_code == 200
            assert _answer(cy, group, "accept").status_code == 200
            old = [_sent_there(who, *chats) for who, chats in (
                (asha, (chat, cys, group)), (ben, (chat, theirs, group)),
                (cy, (cys, theirs, group))) for _ in range(2)]
            for ref, _ in old[::2]:
                _stopped_ago(db, ref, days=31)
            targets = [_target_in(asha, c) for c in (cys, group)]
            meet = threading.Barrier(6)

            def at_once(call, *args):
                meet.wait(20)
                return call(*args)

            def purge(who):
                with PG() as mine:
                    main.purge_personal_data(mine, who.email, who.id)

            def sweep():
                with PG() as mine:
                    for _ in range(5):
                        main.erase_unshared_trips(mine)

            def share():
                return [_share(asha, *targets).status_code for _ in range(3)]

            def take_back():
                answers = [_stop(asha, old[1][0], "group", old[1][1]["group"])]
                try:
                    answers.append(_delete(asha, cys, old[1][1]["chat"]))
                except StaleDataError:
                    pass        # it was erased while it was being deleted
                return answers

            for who in (ben, cy):
                main._soft_delete_account(db, db.query(main.User).filter_by(
                    id=who.id).one())
            with ThreadPoolExecutor(6) as pool:
                done = [pool.submit(at_once, *call) for call in (
                    (purge, ben), (purge, cy), (sweep,), (sweep,), (share,),
                    (take_back,))]
                results = [f.result(90) for f in done]
            assert set(results[4]) <= {200, 404, 409}
            assert {a.status_code for a in results[5]} <= {200, 403, 404}
            assert {why for why, _ in _loose(db)} <= {"sent nowhere"}
            main.erase_unshared_trips(db)
            assert _loose(db) == []
        _clean(db)


@pg_only
@pytest.mark.parametrize("first", ["report", "erase"])
def test_report_of_a_trip_racing_the_erasure_of_its_sender(PG, told, monkeypatch,
                                                           first):
    """One to one. In a group the group's own lock does this."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        asha, ben, chat, _ = _both(db)
        _, sent = _sent_there(asha, chat)
        _ask_deletion_of(db, asha)
        held, once = threading.Event(), threading.Lock()
        name = "_trip_evidence" if first == "report" else "_erase_from_groups"
        go_on = getattr(main, name)

        def wait_for_the_other(session, *args):
            if once.acquire(blocking=False):
                pid = session.connection().exec_driver_sql(
                    "SELECT pg_backend_pid()").scalar()
                held.set()
                _until_blocking(PG, pid)
            return go_on(session, *args)

        def erase():
            with PG() as mine:
                main.purge_personal_data(mine, asha.email, asha.id)

        monkeypatch.setattr(main, name, wait_for_the_other)
        calls = {"report": lambda: _complain(ben, chat, sent["chat"]),
                 "erase": erase}
        with ThreadPoolExecutor(2) as pool:
            one = pool.submit(calls.pop(first))
            assert held.wait(30), one
            (other,) = calls.values()
            results = one.result, pool.submit(other).result
            _received(results[0 if first == "report" else 1](60))
            results[1 if first == "report" else 0](60)
        assert _trip_held(db, ben) == []
        _clean(db)
