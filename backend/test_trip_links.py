"""Links to a trip, sent outside GoYo.

What they have to hold: the link and its page say nothing of the trip; it opens
only for somebody connected with whoever made it, asked again at every read;
everybody else can at most ask to connect; and every link that does not work,
for whatever reason, is refused in the same words.

The people, trips and requests are made with the helpers of test_groups_api.py
and test_shared_trips_api.py.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import os
import re
import sys
import threading
import uuid
from datetime import datetime, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_trip_links.db")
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
from sqlalchemy import or_  # noqa: E402
# Fixtures among them: pytest finds those by name in this module.
from test_connect_request_notice import (  # noqa: E402,F401
    _card, _liked, _liked_you, _no_swipes_left, _swipe)
from test_groups_api import (  # noqa: E402,F401
    PG, _block, _headers, _idle_maintenance, _match, _person, _pg_factory,
    _queries, _restrict, _together, client, pg_only)
from test_groups_notify import _bells, told  # noqa: E402,F401
from test_groups_reports import _admin  # noqa: E402
from test_shared_trips_api import (  # noqa: E402
    STAY, _ago, _both, _clean, _erase, _erased, _get, _not_found, _opened,
    _pair, _payload, _plan, _rows, _sent_there, _share, _shared, _to_chat,
    _trip_held, _trip_refs)

LINKS = "/api/connect/trip-links"
GONE = b'{"detail":"This link doesn\'t work any more"}'


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _clean_links(session):
    session.rollback()
    for table in (main.SharedTripLinkOpener, main.SharedTripLink):
        session.query(table).delete()
    session.query(main.SwipeAction).filter(or_(
        main.SwipeAction.swiper_email.like("%@groups.test"),
        main.SwipeAction.target_email.like("%@groups.test"))).delete()
    session.commit()
    _clean(session)


@pytest.fixture
def db():
    with main.SessionLocal() as session:
        yield session
        _clean_links(session)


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
        _clean_links(session)


# ── Helpers ──────────────────────────────────────────────────────────────────

def _make(person, **fields):
    """The answer to this person making a link to a trip."""
    body = {"client_id": uuid.uuid4().hex, "title": "Spring in Edinburgh",
            "destination": "Edinburgh", "plan": _plan(), "payload": _payload(),
            "include_stay": False, **fields}
    return client.post(LINKS, content=json.dumps(body), headers={
        **_headers(person), "content-type": "application/json"})


def _made(person, **fields):
    """The link's token."""
    return _shared(_make(person, **fields))["token"]


def _ref(db, token):
    db.rollback()
    return (db.query(main.SharedTrip.ref)
              .join(main.SharedTripLink,
                    main.SharedTripLink.shared_trip_id == main.SharedTrip.id)
              .filter(main.SharedTripLink.token == token).scalar())


def _open(person, token):
    return client.post(f"{LINKS}/{token}/open", headers=_headers(person))


def _ask(person, token):
    return client.post(f"{LINKS}/{token}/ask", headers=_headers(person))


def _state(answer):
    assert answer.status_code == 200, answer.text
    for secret in ("@", "1990-04-17", "Surname", "Edinburgh"):
        assert secret not in answer.text, secret
    return answer.json()


def _gone(person, token, how=None):
    """Refused, and to the byte as a link that never was is."""
    for does in ((how,) if how else (_open, _ask)):
        refused, made_up = does(person, token), does(person, "A" * 22)
        assert (refused.status_code, refused.content) == (404, GONE)
        assert (made_up.status_code, made_up.content) == (404, GONE)
        drop = ("date", "x-request-id", "x-response-time")
        assert [h for h in refused.headers.items() if h[0] not in drop] == [
            h for h in made_up.headers.items() if h[0] not in drop]


def _mine(person):
    answer = client.get(LINKS, headers=_headers(person))
    assert answer.status_code == 200, answer.text
    return answer.json()["links"]


def _stop(person, token):
    return client.delete(f"{LINKS}/{token}", headers=_headers(person))


def _link(db, token, **columns):
    assert db.query(main.SharedTripLink).filter_by(token=token).update(
        columns) == 1
    db.commit()


def _of(person):
    """What somebody who isn't connected is shown of this person."""
    return {"name": person.name, "photo_url": person.photo}


def _swipes(db):
    db.rollback()
    return sorted((s.swiper_email, s.target_email, s.action, s.source)
                  for s in db.query(main.SwipeAction)
                  # Other files leave theirs in a database that all of them use.
                  if s.swiper_email.endswith("@groups.test"))


def _matches(db):
    db.rollback()
    return db.query(main.ConnectMatch).filter(
        main.ConnectMatch.user_a.like("%@groups.test")).count()


def _wants(person):
    """{handle: whether "Liked you" says that they want to open a trip}"""
    answer = client.get(f"/api/connect/likes/{person.email}",
                        headers=_headers(person))
    return {p["id"]: p.get("wants_trip", False)
            for p in answer.json()["profiles"]}


# ── Making one ───────────────────────────────────────────────────────────────

def test_a_link_keeps_a_copy_and_is_sent_to_nobody(anywhere, told):
    asha = _person(anywhere)
    before = _rows(anywhere)
    told.clear()
    answer = _shared(_make(asha))
    assert sorted(answer) == ["created_at", "destination", "expires_at", "title",
                              "token", "url"]
    assert re.fullmatch(r"[A-Za-z0-9_-]{22}", answer["token"])
    assert answer["url"] == f"https://goyonders.com/t/{answer['token']}"
    assert answer["title"] == "Spring in Edinburgh"
    assert answer["destination"] == "Edinburgh"
    made, ends = (datetime.strptime(answer[k], "%Y-%m-%d %H:%M:%S")
                  for k in ("created_at", "expires_at"))
    assert ends - made == timedelta(days=30)
    # A trip and nothing else: no chat, no message, no bell.
    assert [now - was for now, was in zip(_rows(anywhere), before)] == [
        1, 0, 0, 0, 0]
    assert (told.live, told.pushes) == ([], [])
    kept = anywhere.query(main.SharedTrip).one()
    assert kept.owner_id == asha.id
    assert STAY not in kept.copy_json and "vegan" not in kept.copy_json
    assert _opened(asha, kept.ref)["mine"] is True


def test_the_answer_does_not_name_a_hidden_stay(db):
    """What it says goes in a picture, outside GoYo."""
    asha = _person(db)
    key = uuid.uuid4().hex
    for _ in range(2):          # made, and asked for again
        answer = _shared(_make(asha, client_id=key, destination=STAY))
        assert answer["destination"] is None and STAY not in json.dumps(answer)
    told = _shared(_make(asha, destination=STAY, include_stay=True))
    assert told["destination"] == STAY


@pytest.mark.parametrize("fields, detail", [
    ({"title": f"A week at {STAY}"}, "says where you're staying"),
    ({"title": " "}, "Give the trip a title"),
    ({"title": "fuck this"}, "inappropriate language"),
    ({"client_id": "short"}, "Invalid request key"),
    ({"client_id": None}, "Invalid request key"),
    ({"plan": {"days": []}}, "")])
def test_a_link_is_refused_what_a_share_is_refused(db, fields, detail):
    asha = _person(db)
    before = _rows(db)
    answer = _make(asha, **fields)
    assert answer.status_code == 400 and detail in answer.json()["detail"]
    assert _rows(db) == before


def test_a_link_is_for_adults_with_a_card_in_good_standing(db):
    young = _person(db, dob=f"{datetime.now().year - 17}-01-01")
    bare, held = _person(db, card=False), _person(db)
    _restrict(db, held)
    for person, status in ((young, 403), (bare, 404), (held, 403)):
        assert _make(person).status_code == status
    assert client.post(LINKS, json={}).status_code == 401
    asha = _person(db)
    odd = client.post(LINKS, content=json.dumps({"client_id": "a" * 10}),
                      headers={**_headers(asha),
                               "content-type": "application/x+json"})
    assert odd.status_code in (415, 422)
    assert db.query(main.SharedTripLink).count() == 0


def test_links_and_shares_have_one_allowance(db, told, monkeypatch):
    asha, ben, chat, _ = _both(db)
    for name in ("_TRIP_SHARES_PER_HOUR", "_TRIP_SHARES_PER_DAY"):
        with monkeypatch.context() as less:
            less.setattr(main, name, 2)
            main._RATE_STORES.clear()
            again = uuid.uuid4().hex
            _made(asha, client_id=again)
            _sent_there(asha, chat)
            assert _make(asha).status_code == 429
            assert _share(asha, _to_chat(asha, chat)).status_code == 429
            _made(asha, client_id=again)            # a retry costs nothing
            _made(ben)                              # nor anybody else


def test_a_retry_gives_the_same_link(anywhere, told):
    asha, ben, chat, _ = _both(anywhere)
    client_id = uuid.uuid4().hex
    first = _shared(_make(asha, client_id=client_id))
    assert _shared(_make(asha, client_id=client_id, title="Another")) == first
    # The id is theirs alone.
    assert _made(ben, client_id=client_id) != first["token"]
    # One that was stopped is not handed out as if it worked.
    assert _stop(asha, first["token"]).status_code == 200
    assert _make(asha, client_id=client_id).status_code == 409


def test_a_link_and_a_share_do_not_answer_for_each_other(db, told):
    asha, _, chat, _ = _both(db)
    linked, sent = uuid.uuid4().hex, uuid.uuid4().hex
    _made(asha, client_id=linked)
    _shared(_share(asha, _to_chat(asha, chat), client_id=sent))
    before = _rows(db)
    # Never "sent", to no chat at all, nor a link nobody has.
    assert _share(asha, _to_chat(asha, chat),
                  client_id=linked).status_code == 409
    assert _make(asha, client_id=sent).status_code == 409
    assert _rows(db) == before


@pg_only
def test_the_same_link_twice_at_once_is_one(PG, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as session:
        asha, client_id = _person(session), uuid.uuid4().hex
        answers = _together(monkeypatch, *[
            lambda: _make(asha, client_id=client_id)] * 2, at="_trip_copy")
        assert [a.status_code for a in answers] == [200, 200]
        assert answers[0].json() == answers[1].json()
        assert session.query(main.SharedTripLink).count() == 1
        _clean_links(session)


# ── Listing and stopping ─────────────────────────────────────────────────────

def test_the_list_is_of_their_own_links_that_work(anywhere):
    asha, ben = _person(anywhere), _person(anywhere, "Ben")
    one, two = _shared(_make(asha, title="One")), _shared(_make(asha, title="Two"))
    old, his = _made(asha), _made(ben)
    _link(anywhere, old, expires_at=_ago(minutes=1))
    assert _mine(asha) == [two, one]
    assert [entry["token"] for entry in _mine(ben)] == [his]
    assert _stop(asha, two["token"]).json() == {"ok": True}
    assert _mine(asha) == [one]


def test_stopping_is_for_whoever_made_it_and_can_be_repeated(anywhere):
    asha, ben = _person(anywhere), _person(anywhere, "Ben")
    token = _made(asha)
    for wrong in (_stop(ben, token), _stop(asha, "A" * 22), _stop(asha, "x")):
        assert (wrong.status_code, wrong.content) == (404, GONE)
    assert client.delete(f"{LINKS}/{token}").status_code == 401
    assert _mine(asha)[0]["token"] == token
    # Restricted, they can still take their own trip back.
    _restrict(anywhere, asha)
    assert _mine(asha)[0]["token"] == token
    assert _stop(asha, token).status_code == 200
    stopped = anywhere.query(main.SharedTripLink.stopped_at).scalar()
    assert _stop(asha, token).status_code == 200
    anywhere.rollback()
    assert anywhere.query(main.SharedTripLink.stopped_at).scalar() == stopped


# ── Opening ──────────────────────────────────────────────────────────────────

def test_somebody_connected_opens_the_trip(anywhere):
    asha, (ben, _) = (a := _person(anywhere, "Ashalata")), _pair(anywhere, a)
    token = _made(asha)
    ref = _ref(anywhere, token)
    _not_found(ben, ref)                 # not by its ref alone
    assert _state(_open(ben, token)) == {"state": "open", "ref": ref}
    trip = _opened(ben, ref)
    assert (trip["title"], trip["mine"]) == ("Spring in Edinburgh", False)
    assert STAY not in json.dumps(trip)
    assert _state(_open(ben, token))["state"] == "open"        # and again
    assert anywhere.query(main.SharedTripLinkOpener).count() == 1


def test_whoever_made_it_opens_it_too_and_is_no_opener(db):
    asha = _person(db)
    token = _made(asha)
    assert _state(_open(asha, token)) == {"state": "open", "ref": _ref(db, token)}
    assert _state(_ask(asha, token))["state"] == "open"
    assert db.query(main.SharedTripLinkOpener).count() == 0
    assert _swipes(db) == []


def test_a_stranger_sees_who_and_nothing_of_the_trip(anywhere, told):
    asha, dee = _person(anywhere, "Ashalata"), _person(anywhere, "Dee")
    token = _made(asha)
    assert _state(_open(dee, token)) == {"state": "ask", "from": _of(asha)}
    _not_found(dee, _ref(anywhere, token))
    # Looking leaves no trace and tells nobody.
    assert anywhere.query(main.SharedTripLinkOpener).count() == 0
    assert (_swipes(anywhere), told.pushes, told.live) == ([], [], [])


@pytest.mark.parametrize("connected", [True, False])
@pytest.mark.parametrize("why", [
    "stopped", "expired", "they blocked", "blocked them", "suspended",
    "deleted", "under age"])
def test_a_link_that_does_not_work_says_only_that(anywhere, why, connected):
    asha, ben = _person(anywhere), _person(anywhere, "Ben")
    if connected:
        _match(anywhere, asha, ben)
    token = _made(asha)
    ref = _ref(anywhere, token)
    if connected:
        assert _state(_open(ben, token))["state"] == "open"
        _opened(ben, ref)

    def account(**columns):
        anywhere.query(main.User).filter_by(id=asha.id).update(columns)
        anywhere.commit()

    if why == "stopped":
        assert _stop(asha, token).status_code == 200
    elif why == "expired":
        _link(anywhere, token, expires_at=_ago(seconds=1))
    elif "block" in why:
        _block(anywhere, *((ben, asha) if why == "they blocked" else (asha, ben)))
    else:
        account(**{"suspended": {"status": "Suspended"},
                   "deleted": {"status": "Deleted"},
                   "under age": {"dob": f"{datetime.now().year - 17}-01-01"}}[why])
    _gone(ben, token)
    # Nor does the trip open for whoever came by it before.
    _not_found(ben, ref)


@pytest.mark.parametrize("token", ["x", "A" * 21, "A" * 23, "A" * 21 + "%00",
                                   "%F0%9F%98%80" * 22])
def test_what_is_no_token_is_refused_alike(anywhere, token):
    ben = _person(anywhere)
    assert _open(ben, token).content == GONE == _ask(ben, token).content


def test_opening_is_for_adults_with_a_card(db):
    token = _made(_person(db))
    young = _person(db, dob=f"{datetime.now().year - 17}-01-01")
    bare = _person(db, card=False)
    for does in (_open, _ask):
        assert does(young, token).status_code == 403
        assert does(bare, token).status_code == 404
        assert does(bare, token).content != GONE
    assert client.post(f"{LINKS}/{token}/open").status_code == 401


def test_a_sharer_under_a_restriction_cannot_be_asked(db):
    asha, dee = _person(db), _person(db, "Dee")
    token = _made(asha)
    ben, _ = _pair(db, asha)
    _restrict(db, asha)
    _gone(dee, token)
    # Whoever is connected with them already loses nothing, as in a chat.
    assert _state(_open(ben, token))["state"] == "open"


def test_a_block_is_felt_however_the_address_is_spelled(db):
    asha, (ben, _) = (a := _person(db)), _pair(db, a)
    token = _made(asha)
    db.add(main.ConnectBlock(blocker_email=ben.email.upper(),
                             blocked_email=asha.email.upper(),
                             created_at=main._now_str()))
    db.commit()
    _gone(ben, token)


def test_opening_has_an_allowance(db, monkeypatch):
    ben, token = _person(db), _made(_person(db))
    monkeypatch.setattr(main, "_TRIP_LINK_TRIES_PER_HOUR", 2)
    assert [_open(ben, t).status_code for t in (token, "A" * 22, token)] == [
        200, 404, 429]


def test_refusals_ask_the_same_of_the_database(anywhere):
    asha, ben = _person(anywhere), _person(anywhere, "Ben")
    blocked, stopped = _made(asha), _made(_person(anywhere))
    _link(anywhere, stopped, stopped_at=_ago(minutes=1))
    _block(anywhere, asha, ben)
    _gone(ben, blocked)
    assert len({_queries(anywhere, lambda t=t: _open(ben, t))
                for t in (blocked, stopped, "A" * 22, "x")}) == 1


# ── Asking to connect ────────────────────────────────────────────────────────

def test_asking_is_a_request_that_opens_the_trip_when_accepted(anywhere, told):
    db = anywhere
    asha, dee = _person(db, "Ashalata"), _person(db, "Dee")
    token = _made(asha)
    ref = _ref(db, token)
    told.clear()
    assert _state(_ask(dee, token)) == {"state": "waiting", "from": _of(asha)}
    assert told.pushes == [([asha.email], "connection_request", {})]
    assert _swipes(db) == [(dee.email, asha.email, "like", "link")]
    assert _wants(asha) == {dee.handle: True}
    assert _state(_open(dee, token))["state"] == "waiting"
    _not_found(dee, ref)
    # Asked again, it is the same request.
    told.clear()
    assert _state(_ask(dee, token))["state"] == "waiting"
    assert (told.pushes, len(_swipes(db))) == ([], 1)

    accepted = _swipe(asha, dee)
    assert accepted.json()["matched"] is True, accepted.text
    chat = accepted.json()["match_id"]
    # Only the one who asked is told of a trip.
    assert sorted(told.pushes, key=str) == sorted([
        ([asha.email], "match", {"match_id": chat}),
        ([dee.email], "match", {"match_id": chat, "trip_ref": ref})], key=str)
    hers, theirs = (json.loads(_bells(db, p)[-1].payload) for p in (asha, dee))
    assert "trip_ref" not in hers and theirs["trip_ref"] == ref
    live = {who: event for who, event in told.live if event["type"] == "match"}
    assert "trip_ref" not in live[asha.email]
    assert live[dee.email]["trip_ref"] == ref
    # From the notice, without the link.
    assert _opened(dee, ref)["title"] == "Spring in Edinburgh"
    assert _state(_open(dee, token)) == {"state": "open", "ref": ref}


def test_a_match_without_a_link_is_told_as_ever(db, told):
    asha, ben = _person(db), _person(db, "Ben")
    _liked(db, ben, asha)
    chat = _swipe(asha, ben).json()["match_id"]
    assert told.pushes == [(sorted([asha.email, ben.email]), "match",
                            {"match_id": chat})]
    assert "trip_ref" not in _bells(db, ben)[-1].payload


def test_a_request_accepted_after_the_link_stopped_names_no_trip(db, told):
    asha, dee = _person(db), _person(db, "Dee")
    token = _made(asha)
    _ask(dee, token)
    assert _stop(asha, token).status_code == 200
    # Still a request, and no more than that.
    assert _wants(asha) == {dee.handle: False}
    told.clear()
    assert _swipe(asha, dee).json()["matched"] is True
    assert "trip_ref" not in _bells(db, dee)[-1].payload
    assert all("trip_ref" not in payload for _, _, payload in told.pushes)


def test_a_link_reaches_somebody_hidden_from_discover(anywhere, told):
    db = anywhere
    asha, dee, eve = (_person(db, n) for n in ("Ashalata", "Dee", "Eve"))
    for person in (asha, dee):
        _card(db, person, discoverable=False)
    token = _made(asha)
    told.clear()
    assert _state(_ask(dee, token))["state"] == "waiting"
    # Told, and shown somebody who is hidden too: they asked themselves.
    assert told.pushes == [([asha.email], "connection_request", {})]
    assert _wants(asha) == {dee.handle: True}
    # By that link only: anybody else is refused as ever.
    assert _swipe(eve, asha).status_code == 404
    # And she may answer them, hidden though they are.
    assert _swipe(asha, dee).json()["matched"] is True


def test_somebody_hidden_can_be_liked_only_by_whom_they_asked(db):
    asha, dee, eve = (_person(db, n) for n in ("Ashalata", "Dee", "Eve"))
    _card(db, dee, discoverable=False)
    _made(eve)
    _ask(dee, _made(asha))
    assert _swipe(eve, dee).status_code == 404
    _restrict(db, dee)
    assert _swipe(asha, dee).status_code == 404


def test_a_pass_from_before_the_link_does_not_count(anywhere, told):
    db = anywhere
    asha, dee = _person(db), _person(db, "Dee")
    assert _swipe(asha, dee, "pass").status_code == 200
    db.query(main.SwipeAction).update({"created_at": _ago(days=2)})
    db.commit()
    token = _made(asha)
    assert _state(_ask(dee, token))["state"] == "waiting"
    assert _wants(asha) == {dee.handle: True}


def test_a_pass_on_the_request_is_final_and_not_told(anywhere, told):
    db = anywhere
    asha, dee = _person(db), _person(db, "Dee")
    first, second = _made(asha), _made(asha)
    _ask(dee, first)
    told.clear()
    assert _swipe(asha, dee, "pass").status_code == 200
    assert (told.pushes, told.live, _wants(asha)) == ([], [], {})
    # They go on waiting, by this link and by any other from before.
    for token in (first, second):
        assert _state(_ask(dee, token))["state"] == "waiting"
        assert _state(_open(dee, token))["state"] == "waiting"
    assert (_wants(asha), told.pushes) == ({}, [])


def test_somebody_shadowbanned_waits_and_reaches_nobody(db, told):
    asha, dee = _person(db), _person(db, "Dee")
    _card(db, dee, shadowbanned=True)
    _liked(db, asha, dee)
    token = _made(asha)
    told.clear()
    assert _state(_ask(dee, token)) == {"state": "waiting", "from": _of(asha)}
    assert _state(_open(dee, token))["state"] == "waiting"
    assert (told.pushes, told.live, _wants(asha)) == ([], [], {})
    assert _matches(db) == 0


def test_whoever_was_liked_already_is_connected_at_once(anywhere, told):
    db = anywhere
    asha, dee = _person(db), _person(db, "Dee")
    _liked(db, asha, dee)
    token = _made(asha)
    ref = _ref(db, token)
    assert _state(_ask(dee, token)) == {"state": "open", "ref": ref}
    assert _opened(dee, ref)
    assert _matches(db) == 1


@pytest.mark.parametrize("again", [_open, _ask])
def test_two_who_asked_are_connected_though_it_failed_then(anywhere, told,
                                                           monkeypatch, again):
    db = anywhere
    asha, dee = _person(db), _person(db, "Dee")
    _liked(db, asha, dee)
    token = _made(asha)
    ref = _ref(db, token)

    def down(*_):
        raise RuntimeError("the server stopped")
    with monkeypatch.context() as broken:
        broken.setattr(main, "_create_match", down)
        with pytest.raises(RuntimeError):
            _ask(dee, token)
    assert _state(again(dee, token)) == {"state": "open", "ref": ref}
    assert _opened(dee, ref)
    assert _matches(db) == 1


def test_a_shadowban_that_is_lifted_lets_the_request_through(db, told):
    asha, dee = _person(db), _person(db, "Dee")
    _card(db, dee, shadowbanned=True)
    _liked(db, asha, dee)
    token = _made(asha)
    assert _state(_ask(dee, token))["state"] == "waiting"
    _card(db, dee, shadowbanned=False)
    assert _state(_open(dee, token))["state"] == "open"


def test_waiting_connects_nobody_who_was_not_liked(db, told):
    asha, dee = _person(db), _person(db, "Dee")
    token = _made(asha)
    for _ in range(2):
        assert _state(_ask(dee, token))["state"] == "waiting"
        assert _state(_open(dee, token))["state"] == "waiting"
    assert _matches(db) == 0


def test_two_who_asked_each_other_get_the_trip_they_asked_for(db, told):
    asha, dee = _person(db), _person(db, "Dee")
    hers, theirs = _made(asha), _made(dee)
    assert _state(_ask(dee, hers))["state"] == "waiting"
    told.clear()
    assert _state(_ask(asha, theirs)) == {
        "state": "open", "ref": _ref(db, theirs)}
    assert _state(_open(dee, hers)) == {"state": "open", "ref": _ref(db, hers)}


def test_an_earlier_like_or_pass_of_their_own_becomes_a_request(db, told):
    asha, dee, eve = (_person(db, n) for n in ("Ashalata", "Dee", "Eve"))
    token = _made(asha)
    _liked(db, dee, asha, "star")
    assert _swipe(eve, asha, "pass").status_code == 200
    for person in (dee, eve):
        # Not "waiting": they have not asked by this link.
        assert _state(_open(person, token))["state"] == "ask"
        assert _state(_ask(person, token))["state"] == "waiting"
    assert _swipes(db) == sorted([(dee.email, asha.email, "star", "deck"),
                                  (eve.email, asha.email, "like", "link")])
    assert _wants(asha) == {dee.handle: True, eve.handle: True}


def test_asking_has_a_daily_limit_of_its_own(anywhere, told, monkeypatch):
    db = anywhere
    monkeypatch.setattr(main, "_TRIP_LINK_ASKS_PER_DAY", 2)
    dee = _person(db, "Dee")
    tokens = [_made(_person(db)) for _ in range(3)]
    assert [_ask(dee, t).status_code for t in tokens] == [200, 200, 429]
    assert _ask(dee, tokens[0]).status_code == 200          # asked already
    assert len(_swipes(db)) == 2
    # Nothing of Discover's allowances, and no way to them from there.
    assert "link" not in main.DAILY_LIKE_LIMIT
    for source in main.DAILY_LIKE_LIMIT:
        assert main._likes_today(db, dee.email, source) == 0
    # Yesterday's do not count.
    db.query(main.SharedTripLinkOpener).update({"asked_at": _ago(days=1)})
    db.commit()
    assert _ask(dee, tokens[2]).status_code == 200


def test_somebody_restricted_may_open_and_not_ask(db):
    asha, dee = _person(db), _person(db, "Dee")
    token = _made(asha)
    _restrict(db, dee)
    assert _state(_open(dee, token))["state"] == "ask"
    assert _ask(dee, token).status_code == 403
    assert _swipes(db) == []


@pg_only
def test_two_who_ask_each_other_at_once_are_connected_once(PG, monkeypatch, told):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as session:
        for _ in range(3):
            asha, dee = _person(session), _person(session, "Dee")
            hers, theirs = _made(asha), _made(dee)
            with monkeypatch.context() as racing:
                answers = _together(racing, lambda: _ask(dee, hers),
                                    lambda: _ask(asha, theirs), at="_trip_link")
            assert [a.status_code for a in answers] == [200, 200]
            session.rollback()
            pair = {asha.email, dee.email}
            # If neither saw the other's, whoever looks next connects them.
            assert _state(_open(dee, hers))["state"] == "open"
            assert _state(_open(asha, theirs))["state"] == "open"
            session.rollback()
            assert len([m for m in session.query(main.ConnectMatch)
                        if {m.user_a, m.user_b} == pair]) == 1
        _clean_links(session)


# ── Reporting ────────────────────────────────────────────────────────────────

def _report(person, ref, reason="Harassment", **body):
    return client.post(f"/api/connect/trips/{ref}/report",
                       headers=_headers(person),
                       json={"reason": reason, **body})


@pytest.mark.parametrize("since", ["", "stopped", "blocked"])
def test_a_trip_opened_by_a_link_can_be_reported(anywhere, told, since):
    db = anywhere
    asha, (ben, _) = (a := _person(db)), _pair(db, a)
    token = _made(asha, plan=_plan("Calton Hill", theme="A foul theme"))
    ref = _ref(db, token)
    assert _state(_open(ben, token))["state"] == "open"
    # Taking it back is no way out for whoever is about to be reported.
    if since == "stopped":
        _stop(asha, token)
    elif since == "blocked":
        _block(db, ben, asha)
    for _ in range(2):
        answer = _report(ben, ref, note="it is about me")
        assert (answer.status_code, answer.json()) == (
            200, {"status": "received"}), answer.text
    (words, when), = _trip_held(db, ben)
    assert words == ("Title: Spring in Edinburgh\nDestination: Edinburgh\n"
                     "Day: A foul theme\nSpot: Calton Hill")
    report = db.query(main.SafetyReport).filter_by(
        reporter_email=ben.email).one()
    assert (report.reported_email, report.reason, report.note) == (
        asha.email, "harassment", "it is about me")
    assert db.query(main.ConnectReport).filter_by(
        reporter_email=ben.email, reported_email=asha.email).count() == 1


def test_a_report_reaches_the_admins_with_what_it_was_about(db, told):
    asha, (ben, _) = (a := _person(db)), _pair(db, a)
    token = _made(asha, title="A foul title")
    assert _state(_open(ben, token))["state"] == "open"
    assert _report(ben, _ref(db, token)).status_code == 200
    db.rollback()
    report = db.query(main.SafetyReport).filter_by(
        reporter_email=ben.email).one()
    seen = json.dumps(_admin("GET", f"reports/{report.id}"))
    assert "Trip opened by a link" in seen
    assert "shared_trip" in seen
    token = main.create_session_token("admin@reports.test", amr="otp")
    found, page, pages = [], 0, 1
    while page < pages:                  # other tests' reports are there too
        page += 1
        inbox = client.get(
            "/api/admin/inbox", params={"view": "reports", "page": page},
            headers={"authorization": f"Bearer {token}"})
        assert inbox.status_code == 200, inbox.text
        body = inbox.json()
        pages = -(-body["total"] // body["page_size"])
        found += [(i["kind"], i["id"]) for i in body["items"]]
    assert ("report", report.id) in found


def test_a_report_counts_against_somebody_spelled_with_capitals(db, told):
    asha, (ben, _) = (a := _person(db)), _pair(db, a)
    token, address = _made(asha), asha.email
    ref = _ref(db, token)
    assert _state(_open(ben, token))["state"] == "open"

    def trust():
        db.rollback()
        return db.query(main.ConnectProfile.trust_score).filter_by(
            user_email=address).scalar()
    before = trust()
    db.query(main.User).filter_by(id=asha.id).update(
        {"email": address.capitalize()})
    db.commit()
    for _ in range(2):
        assert _report(ben, ref).status_code == 200
    db.rollback()
    assert [r.reported_email for r in db.query(main.ConnectReport).filter_by(
        reporter_email=ben.email)] == [address]
    assert trust() == before - main.TRUST_REPORT_PENALTY


def test_only_whoever_could_open_it_by_a_link_can_report_it(db, told):
    asha, ben, chat, _ = _both(db)
    dee = _person(db, "Dee")
    token = _made(asha)
    ref, sent = _ref(db, token), _sent_there(asha, chat)[0]
    _ask(dee, token)
    for person, which in ((dee, ref), (ben, ref), (asha, ref), (ben, sent),
                          (ben, "A" * 22)):
        answer = _report(person, which)
        assert (answer.status_code, answer.content) == (
            404, b'{"detail":"Trip not found"}')
    assert db.query(main.SafetyReport).filter(
        main.SafetyReport.reported_email == asha.email).count() == 0


# ── Clearing up ──────────────────────────────────────────────────────────────

def test_the_sweep_takes_links_that_ended_a_month_ago(anywhere, told):
    db = anywhere
    asha, dee = _person(db), _person(db, "Dee")
    names = ("works", "stopped 29", "stopped 31", "expired 29", "expired 31")
    tokens = {n: _made(asha, title=n) for n in names}
    refs = {n: _ref(db, t) for n, t in tokens.items()}
    for token in tokens.values():
        assert _ask(dee, token).status_code == 200
    for name in names[1:]:
        how, days = name.split()
        _link(db, tokens[name], **{
            "stopped_at" if how == "stopped" else "expires_at":
                _ago(days=int(days))})
    with main.SessionLocal() as session:
        assert main.run_deletion_maintenance(session)["shared_trips_erased"] == 2
    left = ("works", "stopped 29", "expired 29")
    assert _trip_refs(db) == {refs[n] for n in left}
    assert {t for (t,) in db.query(main.SharedTripLink.token)} == {
        tokens[n] for n in left}
    assert db.query(main.SharedTripLinkOpener).count() == 3
    with main.SessionLocal() as session:
        assert main.erase_unshared_trips(session) == 0


def test_erasing_an_account_takes_its_links_and_its_traces(anywhere, told):
    db = anywhere
    asha, dee, eve = (_person(db, n) for n in ("Ashalata", "Dee", "Eve"))
    hers, theirs = _made(asha), _made(dee)
    kept = _ref(db, theirs)
    for person, token in ((dee, hers), (eve, hers), (asha, theirs),
                          (eve, theirs)):
        assert _ask(person, token).status_code == 200
    counts = _erased(db, asha)
    assert (counts["shared_trip_links"],
            counts["shared_trip_link_openers"]) == (1, 3)
    db.rollback()
    assert _trip_refs(db) == {kept}
    assert [o.user_id for o in db.query(main.SharedTripLinkOpener)] == [eve.id]
    assert _state(_open(eve, theirs))["state"] == "waiting"
    _gone(eve, hers)


def test_erasing_a_chat_leaves_a_trip_that_has_a_link(db, told):
    """No trip has both today. One that did would not go with the chat."""
    asha, _, chat, _ = _both(db)
    ref = _ref(db, _made(asha))
    trip = db.query(main.SharedTrip.id).filter_by(ref=ref).scalar()
    db.add(main.SharedTripTarget(shared_trip_id=trip, match_id=chat, message_id=1))
    db.commit()
    assert main._erase_trip_targets(
        db, main.SharedTripTarget.match_id == chat) == (1, 0)
    db.commit()
    assert _trip_refs(db) == {ref}


@pg_only
def test_two_who_opened_each_others_links_are_erased_at_once(PG, monkeypatch,
                                                             told):
    monkeypatch.setattr(main, "SessionLocal", PG)
    from concurrent.futures import ThreadPoolExecutor
    from test_shared_trips_api import _ask_deletion_of
    with PG() as session:
        for _ in range(3):
            asha, dee = _person(session), _person(session, "Dee")
            _ask(dee, _made(asha))
            _ask(asha, _made(dee))
            for person in (asha, dee):
                _ask_deletion_of(session, person)

            def erase(person):
                with PG() as mine:
                    return _erase(mine, person)["users"]
            with ThreadPoolExecutor(2) as pool:
                assert list(pool.map(erase, (asha, dee))) == [1, 1]
        session.rollback()
        assert session.query(main.SharedTripLinkOpener).count() == 0
        _clean_links(session)


@pg_only
def test_the_sweep_and_the_erasure_of_whoever_made_it(PG, monkeypatch, told):
    """Each stops where it is about to take what hangs on the link."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    from concurrent.futures import ThreadPoolExecutor
    from test_shared_trips_api import _ask_deletion_of
    with PG() as session:
        asha, dee = _person(session), _person(session, "Dee")
        token = _made(asha)
        _ask(dee, token)
        _link(session, token, stopped_at=_ago(days=31))
        _ask_deletion_of(session, asha)
        both, real = threading.Barrier(2), main._erase_trip_links

        def meet(session, links):
            try:
                both.wait(timeout=5)
            except threading.BrokenBarrierError:
                pass                     # one of them waits for the other
            return real(session, links)
        monkeypatch.setattr(main, "_erase_trip_links", meet)

        def erase():
            with PG() as mine:
                return _erase(mine, asha)["users"]

        def sweep():
            with PG() as mine:
                return main.erase_unshared_trips(mine)
        with ThreadPoolExecutor(2) as pool:
            erased, swept = pool.submit(erase), pool.submit(sweep)
            assert erased.result() == 1
            assert swept.result() in (0, 1)
        session.rollback()
        assert session.query(main.SharedTripLink).count() == 0
        _clean_links(session)


# ── The page ─────────────────────────────────────────────────────────────────

def test_the_page_is_the_same_for_every_link(db):
    asha = _person(db, "Ashalata")
    works, stopped = _made(asha), _made(asha)
    _stop(asha, stopped)
    pages = []
    for token in (works, stopped, "A" * 22):
        answer = client.get(f"/t/{token}")
        assert answer.status_code == 200
        for secret in ("Edinburgh", "Ashalata", "Calton", "2027", asha.photo):
            assert secret not in answer.text, secret
        pages.append((answer.text.replace(token, "?"), {
            k: v for k, v in answer.headers.items()
            if k not in ("date", "x-request-id", "x-response-time")}))
    assert pages[0] == pages[1] == pages[2]
    assert 'name="robots" content="noindex"' in pages[0][0]
    assert client.head(f"/t/{works}").status_code == 200


def test_the_page_asks_the_database_nothing(db):
    token = _made(_person(db))
    assert _queries(db, lambda: client.get(f"/t/{token}")) == 0


@pytest.mark.parametrize("token", ["x", "A" * 21, "A" * 23, "%3Cscript%3E"])
def test_a_link_cut_short_says_so(token):
    answer = client.get(f"/t/{token}")
    assert answer.status_code == 404
    assert "incomplete" in answer.text
    assert "script>" not in answer.text.split("<main")[1].split("</main>")[0]
