"""Who is told what when something happens in a group: live events, the bell and
pushes.

What it has to hold: the live event reaches everybody in the group as their own
phone would read it and nobody else; the bell and a push say that something
happened and never where, who or what; a block shows only to whoever made it;
and no failure in telling people costs the person what they did.

The people, groups and requests are made with the helpers of test_groups_api.py.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import json
import logging
import os
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from types import SimpleNamespace

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_groups_notify.db")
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
from sqlalchemy import text  # noqa: E402
# Fixtures among them: pytest finds those by name in this module.
from test_groups_api import (  # noqa: E402,F401
    PG, _account, _answer, _block, _cancel, _close, _create, _delete,
    _drop_photo, _edit, _fill, _friend, _headers, _idle_maintenance, _join,
    _keys, _leave, _like, _made_by, _mark_read, _mute, _page, _person,
    _pg_factory, _queries, _remove, _rename, _restrict, _reword, _seal, _send,
    _send_invites, _sent, _set_member, _set_photo, _set_role, _talk, client,
    db, pg_only, storage)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── What was sent ────────────────────────────────────────────────────────────

class _Told:
    """Everything sent to open apps and to phones, in order."""

    def __init__(self):
        self.live, self.pushes = [], []

    def push(self, address, payload):
        # As it goes over the wire: what cannot be written as JSON fails here.
        self.live.append((address, json.loads(json.dumps(payload))))

    def to_devices(self, session, emails, kind, payload):
        if emails:
            self.pushes.append((sorted(emails), kind, payload))

    def clear(self):
        self.live.clear()
        self.pushes.clear()

    def events(self, kind):
        """[(address, the rest of the event)] of this type, by address."""
        return sorted(((who, {k: v for k, v in event.items() if k != "type"})
                       for who, event in self.live if event["type"] == kind),
                      key=lambda e: e[0])

    def heard(self, kind):
        """The addresses that got one, each as often as it did."""
        return [who for who, _ in self.events(kind)]

    def pushed(self, kind):
        """The addresses a push of this kind went to."""
        return sorted(e for emails, k, _ in self.pushes for e in emails
                      if k == kind)


@pytest.fixture
def told(monkeypatch):
    seen = _Told()
    monkeypatch.setattr(main._connect_ws, "push", seen.push)
    monkeypatch.setattr(main, "_push_to_devices", seen.to_devices)
    main._GROUP_PUSHED.clear()
    yield seen
    main._GROUP_PUSHED.clear()


def _of(*people):
    return sorted(p.email for p in people)


def _bells(db, person, kind=None):
    """This person's bell rows about groups, oldest first."""
    db.rollback()
    rows = (db.query(main.ConnectNotification)
              .filter(main.ConnectNotification.user_email == person.email)
              .order_by(main.ConnectNotification.id).populate_existing())
    return [r for r in rows
            if kind in (None, json.loads(r.payload).get("kind"))]


def _with_bell(db, kind, *people):
    """Those of `people` who have a bell row of this kind."""
    return _of(*(p for p in people if _bells(db, p, kind)))


def _look_at_the_bell(person):
    path = f"/api/connect/notifications/{person.email}"
    assert client.post(f"{path}/seen",
                       headers=_headers(person)).status_code == 200


def _everybody(db, told):
    """A group with an admin and two members, and one person for every way of
    being outside it. Nothing told so far is kept."""
    asha = _person(db, "Ashalata")
    ben, cy, dee = (_friend(db, asha, n) for n in ("Benedikt", "Cyprian",
                                                   "Deepika"))
    group = _made_by(db, asha, ben, cy)
    assert _send_invites(asha, group, [dee]).status_code == 200
    outside = [_person(db, "Stranger")]
    for status in ("declined", "cancelled", "left", "removed"):
        person = _person(db, status)
        _join(db, group, person, status=status, role="admin")
        # Everything but the status says they could read it.
        _set_member(db, group, person, first_message_id=1, last_read_id=1)
        outside.append(person)
    told.clear()
    return SimpleNamespace(group=group, asha=asha, ben=ben, cy=cy, dee=dee,
                           inside=(asha, ben, cy), outside=(dee, *outside))


# ── A new message ────────────────────────────────────────────────────────────

def test_message_reaches_everybody_in_the_group_and_nobody_else(db, told):
    c = _everybody(db, told)
    said = _sent(_talk(c.ben, c.group))
    assert len(told.live) == 3
    assert told.heard("group_message") == _of(*c.inside)
    # Each is told what their own page would show, the sender's other phones too.
    for person in c.inside:
        (event,) = [e for who, e in told.events("group_message")
                    if who == person.email]
        assert event == {"ref": c.group.ref, "quiet": False,
                         "message": _page(person, c.group)["messages"][-1]}
        assert event["message"]["mine"] == (person is c.ben)
        assert event["message"]["client_id"] == (
            said["client_id"] if person is c.ben else None)
    assert told.pushes == [(_of(c.asha, c.cy), "group_message",
                            {"ref": c.group.ref})]
    everyone = (*c.inside, *c.outside)
    assert _with_bell(db, "group_message", *everyone) == _of(c.asha, c.cy)
    (row,) = _bells(db, c.cy, "group_message")
    assert json.loads(row.payload) == {
        "title": "New group message", "body": "Update GoYo to see it.",
        "kind": "group_message", "ref": c.group.ref}
    assert (row.type, row.seen, bool(row.pinned)) == ("admin", False, False)


def test_message_from_somebody_blocked_tells_only_the_open_app(db, told):
    """...which shows it as the chat does. For whoever was blocked nothing is
    different, or the group would tell them."""
    c = _everybody(db, told)
    before = _sent(_talk(c.ben, c.group))
    (_, usual), = [e for e in told.events("group_message")
                   if e[0] == c.ben.email]
    main._GROUP_PUSHED.clear()
    told.clear()
    old = [r.id for r in _bells(db, c.cy)]
    db.query(main.ConnectNotification).filter(
        main.ConnectNotification.id.in_(old)).delete()
    _block(db, c.cy, c.ben)

    said = _sent(_talk(c.ben, c.group))
    assert told.heard("group_message") == _of(*c.inside)
    events = dict(told.events("group_message"))
    shown = events[c.cy.email]["message"]
    assert shown == _page(c.cy, c.group)["messages"][-1]
    assert (shown["hidden"], shown["text"], shown["sender"]) == (
        True, None, None)
    assert told.pushed("group_message") == _of(c.asha)
    assert _bells(db, c.cy) == []

    def alike(message):
        return {k: v for k, v in message.items()
                if k not in ("id", "text", "client_id", "created_at")}
    assert alike(events[c.ben.email]["message"]) == alike(usual["message"])
    assert alike(said) == alike(before)

    # The other way round nothing is hidden: the blocked person hears all.
    told.clear()
    main._GROUP_PUSHED.clear()
    _sent(_talk(c.cy, c.group))
    assert not dict(told.events("group_message"))[
        c.ben.email]["message"]["hidden"]
    assert told.pushed("group_message") == _of(c.asha, c.ben)
    assert _with_bell(db, "group_message", c.ben) == _of(c.ben)


def test_message_is_not_for_somebody_who_joined_after_it(db, told):
    c = _everybody(db, told)
    early = _sent(_talk(c.asha, c.group))["id"]
    told.clear()
    assert _answer(c.dee, c.group, "accept").status_code == 200
    told.clear()
    # As if Dee had joined after it was saved and before anybody was told.
    main._group_notify_message(c.group.id, c.group.ref, early)
    assert told.heard("group_message") == _of(*c.inside)
    assert c.dee.email not in told.pushed("group_message")
    assert _bells(db, c.dee, "group_message") == []
    for change in (lambda: _reword(c.asha, c.group, early),
                   lambda: _like(c.ben, c.group, early),
                   lambda: _delete(c.asha, c.group, early)):
        told.clear()
        assert change().status_code == 200
        assert told.heard("group_message_changed") == _of(*c.inside)

    # What it answers is not told to them either.
    here = _sent(_talk(c.asha, c.group))["id"]
    _set_member(db, c.group, c.dee, first_message_id=here + 1)
    told.clear()
    _sent(_talk(c.asha, c.group, reply_to_id=here))
    quotes = {who: e["message"]["reply_to_id"]
              for who, e in told.events("group_message")}
    assert quotes == {**dict.fromkeys(_of(*c.inside), here), c.dee.email: None}


def test_message_to_somebody_who_muted_the_group_does_not_ring(db, told):
    c = _everybody(db, told)
    assert _mute(c.cy, c.group).status_code == 200
    assert _mute(c.ben, c.group, hours=2).status_code == 200
    assert told.live == []                       # nobody is told of a mute
    _sent(_talk(c.asha, c.group))
    assert told.pushes == []
    # The open app is told, and that it is not to make anything of it.
    assert {who: e["quiet"] for who, e in told.events("group_message")} == {
        c.asha.email: False, c.ben.email: True, c.cy.email: True}
    assert _with_bell(db, "group_message", *c.inside) == []
    # Ben's has ended since.
    _set_member(db, c.group, c.ben, muted_until=(
        datetime.now() - timedelta(seconds=1)).isoformat())
    _sent(_talk(c.asha, c.group))
    assert told.pushed("group_message") == _of(c.ben)
    assert _with_bell(db, "group_message", *c.inside) == _of(c.ben)


def test_muting_a_group_clears_its_messages_from_the_bell_and_nothing_else(
        db, told):
    c = _everybody(db, told)
    other = _made_by(db, c.asha, c.ben)
    for group in (c.group, other):
        _sent(_talk(c.asha, group))
    _send_invites(c.asha, _made_by(db, c.asha), [c.ben])
    assert len(_bells(db, c.ben, "group_message")) == 2
    invited = len(_bells(db, c.ben, "group_invite"))
    assert invited and _mute(c.ben, c.group).status_code == 200
    left = [json.loads(r.payload)["ref"]
            for r in _bells(db, c.ben, "group_message")]
    assert len(left) == 1 and left != [c.group.ref]
    assert len(_bells(db, c.ben, "group_invite")) == invited
    assert _with_bell(db, "group_message", c.cy) == _of(c.cy)


def test_message_leaves_no_bell_row_for_somebody_who_turned_the_bell_off(
        db, told):
    c = _everybody(db, told)
    for person, wants in ((c.ben, False), (c.cy, None)):    # None: never asked
        db.query(main.User).filter_by(id=person.id).update(
            {"notif_in_app": wants})
    db.commit()
    _sent(_talk(c.asha, c.group))
    assert _with_bell(db, "group_message", *c.inside) == _of(c.cy)
    assert told.heard("group_message") == _of(*c.inside)
    assert told.pushed("group_message") == _of(c.ben, c.cy)


def test_message_to_a_restricted_member_arrives_and_to_no_closed_account(
        db, told):
    """Somebody restricted may read, just not write."""
    c = _everybody(db, told)
    more = [_friend(db, c.asha, n) for n in ("Elif", "Farid")]
    for person, status in zip(more, ("Suspended", "Deleted")):
        _join(db, c.group, person)
        _set_member(db, c.group, person, first_message_id=1)
        _account(db, person, status)
    _restrict(db, c.ben)
    said = _sent(_talk(c.asha, c.group))["id"]
    assert _like(c.asha, c.group, said).status_code == 200
    for kind in ("group_message", "group_message_changed"):
        assert told.heard(kind) == _of(*c.inside)
    assert told.pushed("group_message") == _of(c.ben, c.cy)
    assert _with_bell(db, "group_message", *c.inside, *more) == _of(c.ben, c.cy)
    assert _rename(c.asha, c.group).status_code == 200
    assert told.heard("group_changed") == _of(*c.inside)


def test_message_sent_again_tells_nobody_again(db, told):
    c = _everybody(db, told)
    sealed, ours = _seal(_keys(c.asha, c.group)[1]["1"], "hello"), "a" * 20
    first = _sent(_send(c.asha, c.group, sealed, client_id=ours))
    told.clear()
    main._GROUP_PUSHED.clear()
    rows = [(r.id, r.created_at) for r in _bells(db, c.ben)]
    assert _sent(_send(c.asha, c.group, sealed, client_id=ours)) == first
    assert (told.live, told.pushes) == ([], [])
    assert [(r.id, r.created_at) for r in _bells(db, c.ben)] == rows


def test_message_that_is_refused_tells_nobody(db, told):
    c = _everybody(db, told)
    for refused in (_send(c.asha, c.group, "junk"), _talk(c.asha, c.group, " "),
                    _talk(c.asha, c.group, reply_to_id=10 ** 8),
                    _send(c.dee, c.group, "junk")):
        assert refused.status_code >= 400
    assert (told.live, told.pushes) == ([], [])
    assert _with_bell(db, "group_message", *c.inside) == []


def test_message_reaches_the_open_app_of_a_real_socket(db):
    """The address in the path as the account spells it: the socket is kept
    under it in lower case, and the bell's rows are read as it is spelled."""
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    mixed = ben.email.replace("@groups.test", "@Groups.test")
    db.query(main.User).filter_by(id=ben.id).update({"email": mixed})
    db.commit()
    main._TOKEN_VERSIONS.clear()
    ben.email = mixed
    with client.websocket_connect(f"/ws/connect/{mixed}") as socket:
        socket.send_text(json.dumps(
            {"token": main.create_session_token(mixed)}))
        assert socket.receive_json() == {"type": "ready"}
        said = _sent(_talk(asha, group))
        # Behind it, so that a message that never comes fails and not hangs.
        main._connect_ws.push(mixed.lower(), {"type": "nothing came"})
        event = socket.receive_json()
    assert (event["type"], event["ref"]) == ("group_message", group.ref)
    assert event["message"]["id"] == said["id"]
    seen = client.get(f"/api/connect/notifications/{mixed}",
                      headers=_headers(ben)).json()["notifications"]
    assert [n["payload"]["kind"] for n in seen] == ["group_message"]
    assert _leave(ben, group).status_code == 200
    assert _bells(db, ben) == []


# ── A busy group ─────────────────────────────────────────────────────────────

def test_busy_group_pushes_once_until_it_is_read(db, told):
    c = _everybody(db, told)
    first = _sent(_talk(c.asha, c.group))["id"]
    for _ in range(3):
        last = _sent(_talk(c.asha, c.group))["id"]
    assert told.pushed("group_message") == _of(c.ben, c.cy)
    # Never fewer live events or no bell for it.
    assert len(told.live) == 4 * 3
    assert _with_bell(db, "group_message", *c.inside) == _of(c.ben, c.cy)
    # Ben reads as far as the one he was told of; Cy opens nothing.
    assert first < last
    assert _mark_read(c.ben, c.group, first).status_code == 200
    told.clear()
    _sent(_talk(c.asha, c.group))
    assert told.pushed("group_message") == _of(c.ben)
    # Another group is another matter.
    other = _made_by(db, c.asha, c.cy)
    _sent(_talk(c.asha, other))
    assert told.pushes[-1] == (_of(c.cy), "group_message", {"ref": other.ref})


def _due(monkeypatch, now, group_id, rows, message_id):
    with monkeypatch.context() as clock:
        clock.setattr(main, "time", SimpleNamespace(monotonic=lambda: now))
        return main._group_push_due(group_id, rows, message_id)


def _reader(uid, last_read_id=None):
    return SimpleNamespace(id=uid, email=f"{uid}", last_read_id=last_read_id)


def test_busy_group_is_quiet_for_sixty_seconds_and_no_longer(told, monkeypatch):
    def due(now, message_id, read=None):
        return _due(monkeypatch, now, 1, [_reader(7, read)], message_id)

    assert due(1000.0, 10) == ["7"]
    assert due(1059.9, 11) == []                 # does not start the minute anew
    assert due(1059.9, 12, read=9) == []         # read, but not that one
    assert due(1060.0, 13) == ["7"]
    assert due(1060.1, 14, read=12) == []        # it is now about 13
    assert due(1060.2, 15, read=13) == ["7"]


def test_busy_group_memory_is_bounded(told, monkeypatch):
    monkeypatch.setattr(main, "_GROUP_PUSHED_MAX", 3)
    people = [_reader(n) for n in range(5)]
    assert len(_due(monkeypatch, 0.0, 1, people, 10)) == 5
    # The oldest are forgotten, which costs them one more push.
    assert list(main._GROUP_PUSHED) == [(1, 2), (1, 3), (1, 4)]
    assert _due(monkeypatch, 1.0, 1, people, 11) == ["0", "1"]
    # What is a minute old is dropped by whoever comes next.
    assert _due(monkeypatch, 61.0, 2, people[:1], 12) == ["0"]
    assert list(main._GROUP_PUSHED) == [(2, 0)]


# ── The bell ─────────────────────────────────────────────────────────────────

def test_bell_refreshes_an_unseen_row_and_follows_a_seen_one(db, told):
    c = _everybody(db, told)
    _sent(_talk(c.asha, c.group))
    (row,) = _bells(db, c.ben, "group_message")
    # And one that is not about this group, to be left alone.
    db.query(main.ConnectNotification).filter_by(id=row.id).update(
        {"created_at": "2026-01-01 00:00:00"})
    db.add(main.ConnectNotification(
        user_email=c.ben.email, type="admin", seen=False,
        created_at="2026-01-01 00:00:00", payload=json.dumps(
            {"title": "Hello", "kind": "group_message", "ref": "x" * 22})))
    db.commit()
    _sent(_talk(c.cy, c.group))
    same, other = _bells(db, c.ben, "group_message")
    assert same.id == row.id and same.created_at > "2026-01-01 00:00:00"
    assert other.created_at == "2026-01-01 00:00:00"
    _look_at_the_bell(c.ben)
    _sent(_talk(c.asha, c.group))
    rows = _bells(db, c.ben, "group_message")
    assert [r.seen for r in rows] == [True, True, False]
    # An invitation to the same group is a row of its own.
    assert len(_bells(db, c.dee)) == 1


def test_bell_forgets_an_invitation_once_it_is_settled(db, told):
    asha = _person(db)
    ben = _friend(db, asha)
    for settle in (lambda g: _answer(ben, g, "accept"),
                   lambda g: _answer(ben, g, "decline"),
                   lambda g: _cancel(asha, g, ben), lambda g: _close(asha, g),
                   lambda g: _leave(asha, g)):   # the last one: it ends
        for seen in (False, True):
            group = SimpleNamespace(ref=_create(asha, [ben]).json()["ref"])
            other = SimpleNamespace(ref=_create(asha, [ben]).json()["ref"])
            if seen:
                _look_at_the_bell(ben)
            assert settle(group).status_code == 200
            left = [json.loads(r.payload)["ref"] for r in _bells(db, ben)]
            assert left == [other.ref]
            assert _close(asha, other).status_code == 200
            db.query(main.ConnectGroupAction).delete()
            db.commit()


@pytest.mark.parametrize("end", ["leave", "remove", "close"])
def test_bell_forgets_a_group_somebody_is_out_of(db, told, end):
    c = _everybody(db, told)
    _sent(_talk(c.asha, c.group))
    assert _with_bell(db, "group_message", *c.inside) == _of(c.ben, c.cy)
    gone = {"leave": lambda: _leave(c.ben, c.group),
            "remove": lambda: _remove(c.asha, c.group, c.ben),
            "close": lambda: _close(c.asha, c.group)}[end]()
    assert gone.status_code == 200
    everyone = (*c.inside, *c.outside)
    if end == "close":
        assert [_bells(db, p) for p in everyone] == [[]] * len(everyone)
    else:
        assert _bells(db, c.ben) == []
        assert _with_bell(db, "group_message", *c.inside) == _of(c.cy)
        assert _with_bell(db, "group_invite", *everyone) == _of(c.dee)


def test_bell_has_nothing_from_a_group_closed_or_left_meanwhile(db, told):
    """The message was saved first and the telling comes second."""
    c = _everybody(db, told)
    said = _sent(_talk(c.asha, c.group))["id"]
    for change in (lambda: _leave(c.ben, c.group),
                   lambda: _close(c.asha, c.group)):
        assert change().status_code == 200
        told.clear()
        main._GROUP_PUSHED.clear()
        main._group_notify_message(c.group.id, c.group.ref, said)
        assert _bells(db, c.ben) == []
        assert c.ben.email not in (told.heard("group_message")
                                   + told.pushed("group_message"))
    assert (told.live, told.pushes, _bells(db, c.cy)) == ([], [], [])


# ── A message that changes ───────────────────────────────────────────────────

def test_changed_message_is_told_as_their_page_shows_it_but_not_who_likes_it(
        db, told):
    c = _everybody(db, told)
    _block(db, c.cy, c.ben)
    said = _sent(_talk(c.ben, c.group))["id"]
    rows = [(r.id, r.created_at) for p in c.inside for r in _bells(db, p)]
    for change in (lambda: _reword(c.ben, c.group, said),
                   lambda: _like(c.asha, c.group, said),
                   lambda: _like(c.ben, c.group, said),
                   lambda: _like(c.asha, c.group, said, False),
                   lambda: _delete(c.asha, c.group, said)):
        told.clear()
        assert change().status_code == 200
        assert len(told.live) == 3 and told.pushes == []
        for person, (who, event) in zip(
                sorted(c.inside, key=lambda p: p.email),
                told.events("group_message_changed")):
            page = _page(person, c.group)["messages"][-1]
            del page["liked"]
            assert (who, event) == (person.email, {"ref": c.group.ref,
                                                   "message": page})
            assert page["hidden"] == (person is c.cy)
    assert [(r.id, r.created_at) for p in c.inside
            for r in _bells(db, p)] == rows


def test_changed_message_is_not_told_when_nothing_changed(db, told):
    c = _everybody(db, told)
    said = _sent(_talk(c.ben, c.group))["id"]
    assert _like(c.asha, c.group, said).status_code == 200
    told.clear()
    assert _like(c.asha, c.group, said).status_code == 200
    assert _like(c.cy, c.group, said, False).status_code == 200
    assert _delete(c.cy, c.group, said).status_code == 403
    assert _edit(c.ben, c.group, said, "junk").status_code == 400
    assert (told.live, told.pushes) == ([], [])


def test_changed_message_is_told_once_for_a_like_that_lost_to_its_own_retry(
        db, told, monkeypatch):
    c = _everybody(db, told)
    said, now = _sent(_talk(c.ben, c.group))["id"], main._now_str
    told.clear()

    def overtaken():
        monkeypatch.setattr(main, "_now_str", now)
        assert _like(c.asha, c.group, said).status_code == 200
        return now()

    monkeypatch.setattr(main, "_now_str", overtaken)
    assert _like(c.asha, c.group, said).json() == {"liked": True, "likes": 1}
    assert told.heard("group_message_changed") == _of(*c.inside)


# ── Anything else in a group ─────────────────────────────────────────────────

def _who_hears(c, told, call):
    """Everybody who was told to look at the group again, once each."""
    told.clear()
    assert call().status_code == 200
    assert told.pushes == []
    assert all(event == {"type": "group_changed", "ref": c.group.ref}
               for _, event in told.live)
    return told.heard("group_changed")


def test_group_change_reaches_the_people_who_would_see_it(db, told, storage):
    c = _everybody(db, told)
    asha, ben, cy, dee, group = c.asha, c.ben, c.cy, c.dee, c.group
    fay = _friend(db, asha, "Fay")
    steps = [
        (lambda: _rename(asha, group), c.inside),
        (lambda: _rename(asha, group), ()),              # it has that name
        (lambda: _set_photo(asha, group), c.inside),
        (lambda: _drop_photo(asha, group), c.inside),
        (lambda: _drop_photo(asha, group), ()),
        (lambda: _set_role(asha, group, ben, "admin"), c.inside),
        (lambda: _set_role(asha, group, ben, "admin"), ()),
        # Members are not shown who is invited.
        (lambda: _answer(dee, group, "decline"), (asha, ben, dee)),
        (lambda: _send_invites(asha, group, [ben]), ()),  # nobody new
    ]
    for step, (call, hear) in enumerate(steps):
        assert _who_hears(c, told, call) == _of(*hear), step
    assert _send_invites(asha, group, [fay]).status_code == 200
    assert _who_hears(c, told, lambda: _cancel(asha, group, fay)
                      ) == _of(asha, ben, fay)
    assert _send_invites(asha, group, [fay]).status_code == 200
    assert _who_hears(c, told, lambda: _answer(fay, group, "accept")
                      ) == _of(*c.inside, fay)
    assert _who_hears(c, told, lambda: _answer(fay, group, "accept")) == []
    assert _who_hears(c, told, lambda: _remove(asha, group, fay)
                      ) == _of(*c.inside, fay)
    assert _who_hears(c, told, lambda: _leave(cy, group)) == _of(
        asha, ben, cy)
    assert _send_invites(asha, group, [fay]).status_code == 200
    # Cy too, who kept the chat until now.
    assert _who_hears(c, told, lambda: _close(asha, group)
                      ) == _of(asha, ben, cy, fay)


def test_group_its_last_member_left_is_gone_for_whoever_was_invited(
        db, told):
    asha = _person(db)
    ben = _friend(db, asha)
    c = SimpleNamespace(group=SimpleNamespace(
        ref=_create(asha, [ben]).json()["ref"]))
    assert _who_hears(c, told, lambda: _leave(asha, c.group)) == _of(
        asha, ben)
    assert _bells(db, ben) == []


# ── Invitations ──────────────────────────────────────────────────────────────

@pytest.mark.parametrize("how", ["create", "invite"])
def test_invitation_tells_whoever_was_invited(db, told, how):
    asha = _person(db)
    member, ben, cy = (_friend(db, asha) for _ in range(3))
    db.query(main.User).filter_by(id=cy.id).update({"notif_in_app": False})
    db.commit()
    if how == "create":
        again = {"client_id": "b" * 20}
        ref, hears = _create(asha, [ben, cy], **again).json()["ref"], [asha]
        assert _create(asha, [ben, cy], **again).status_code == 200
    else:
        group = _made_by(db, asha, member)
        told.clear()
        ref, hears = group.ref, [asha]
        answer = _send_invites(asha, group, [ben, cy, member])
        assert answer.status_code == 200
    assert told.events("group_invite") == [
        (e, {"ref": ref}) for e in _of(ben, cy)]
    assert told.heard("group_changed") == _of(*hears)
    assert told.pushes == [(_of(ben, cy), "group_invite", {"ref": ref})]
    assert _with_bell(db, "group_invite", asha, member, ben, cy) == _of(ben)
    (row,) = _bells(db, ben)
    assert json.loads(row.payload) == {
        "title": "Group invitation", "body": "Update GoYo to see it.",
        "kind": "group_invite", "ref": ref}


def test_invitation_sent_again_the_same_day_is_only_live(db, told):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha)

    def cancel_and_invite():
        assert _cancel(asha, group, ben).status_code == 200
        told.clear()
        assert _send_invites(asha, group, [ben]).status_code == 200
        assert told.heard("group_invite") == _of(ben)
        return told.pushed("group_invite"), len(_bells(db, ben))

    assert _send_invites(asha, group, [ben]).status_code == 200
    assert told.pushed("group_invite") == _of(ben)
    assert [cancel_and_invite() for _ in range(3)] == [([], 0)] * 3
    # A day later it is news again, once.
    _set_member(db, group, ben, notified_at=(
        datetime.now() - timedelta(days=1, seconds=2)
    ).strftime("%Y-%m-%d %H:%M:%S"))
    assert [cancel_and_invite() for _ in range(2)] == [
        (_of(ben), 1), ([], 0)]
    # And the day is counted for each group by itself.
    told.clear()
    assert _create(asha, [ben]).status_code == 200
    assert told.pushed("group_invite") == _of(ben)


# ── Nothing given away ───────────────────────────────────────────────────────

class _InlinePool:
    def submit(self, call, *args):
        call(*args)


def test_nothing_sent_or_logged_says_who_where_or_what(
        db, told, monkeypatch, caplog, capfd):
    """Through the real push sender this time, as far as the request to FCM."""
    monkeypatch.undo()
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda *a, **k: {})
    monkeypatch.setattr(main._connect_ws, "push", told.push)
    wire, answers = [], []

    def post(url, body):
        wire.append(body["message"])
        return 500, None

    monkeypatch.setattr(main, "_PUSH_SENDER", ("project", post))
    monkeypatch.setattr(main, "_PUSH_POOL", _InlinePool())
    caplog.set_level(logging.DEBUG)
    asha = _person(db, "Ashalata")
    ben, cy = (_friend(db, asha, n) for n in ("Benedikt", "Cyprian"))
    for person in (asha, ben, cy):
        db.add(main.PushDevice(user_email=person.email,
                               token=f"phone-{person.id}", platform="android"))
    db.commit()
    try:
        name, words = "Harris in June", "meet me at the ferry"
        ref = _create(asha, [ben, cy], name=name).json()["ref"]
        group = SimpleNamespace(ref=ref)
        assert [_answer(p, group, "accept").status_code
                for p in (ben, cy)] == [200, 200]
        sealed = _seal(_keys(asha, group)[1]["1"], words)
        answers.append(_sent(_send(asha, group, sealed)))
        assert _remove(asha, group, cy).status_code == 200
        # A failure is logged too.
        monkeypatch.setattr(main, "_group_told", lambda session, *a: (
            session.execute(text("SELECT :who FROM nowhere"),
                            {"who": ben.email})))
        assert _like(ben, group, answers[0]["id"]).status_code == 200
    finally:
        db.rollback()
        db.query(main.PushDevice).filter(
            main.PushDevice.user_email.like("%@groups.test")).delete(
                synchronize_session=False)
        db.commit()
    assert sorted((m["token"], m["data"]["kind"]) for m in wire) == sorted(
        (f"phone-{p.id}", kind) for p in (ben, cy)
        for kind in ("group_invite", "group_message"))
    db.rollback()
    rows = [r.payload for (r,) in db.execute(
        main.select(main.ConnectNotification)).all() if ref in r.payload]
    assert len(rows) == 1                        # Ben's: Cy's went with him
    logged = caplog.text + "".join(capfd.readouterr())
    assert "_group_notify_message: OperationalError" in logged
    ours = "\n".join(r.getMessage() for r in caplog.records
                     if r.name.startswith("goyo"))
    said = {"push": json.dumps([{k: v for k, v in m.items() if k != "token"}
                                for m in wire]),
            "bell": "".join(rows), "log": ours}
    for where, held in said.items():
        for secret in ("Ashalata", "Benedikt", "Cyprian", name, words, sealed,
                       asha.email, ben.email, cy.email, "@", asha.handle,
                       ben.handle, "Surname"):
            assert secret not in held, (where, secret)
    # A live event may say who and what, to its reader alone; never an address.
    live = json.dumps([event for _, event in told.live])
    assert sealed in live
    for secret in ("@", name, words, "Surname", "1990-04-17"):
        assert secret not in live


# ── When telling fails ───────────────────────────────────────────────────────

def _breaks_in_python(monkeypatch):
    def broken(*args, **how):
        raise RuntimeError("somebody@groups.test")
    monkeypatch.setattr(main, "_group_told", broken)


def _breaks_in_the_database(monkeypatch):
    monkeypatch.setattr(main, "_group_told", lambda session, *a: (
        session.execute(text("SELECT 1 FROM nowhere"))))


def _breaks_at_the_socket(monkeypatch):
    def broken(*args):
        raise RuntimeError("somebody@groups.test")
    monkeypatch.setattr(main._connect_ws, "push", broken)


def _every_action(db, storage):
    """The answers to every route that tells somebody."""
    asha = _person(db)
    ben, cy = _friend(db, asha), _friend(db, asha)
    answers = [_create(asha, [ben])]
    group = SimpleNamespace(ref=answers[0].json()["ref"])
    answers += [_answer(ben, group, "accept"), _send_invites(asha, group, [cy]),
                _cancel(asha, group, cy), _send_invites(asha, group, [cy]),
                _answer(cy, group, "decline"), _rename(asha, group),
                _set_photo(asha, group), _drop_photo(asha, group),
                _set_role(asha, group, ben, "admin"), _talk(asha, group)]
    said = answers[-1].json()["id"]
    answers += [_like(ben, group, said), _reword(asha, group, said),
                _delete(asha, group, said), _remove(asha, group, ben),
                _send_invites(asha, group, [ben]), _leave(asha, group)]
    other = SimpleNamespace(ref=_create(asha, [ben]).json()["ref"])
    return [*answers, _answer(ben, other, "accept"), _leave(ben, other),
            _close(asha, other)]


@pytest.mark.parametrize("breaks", [
    _breaks_in_python, _breaks_in_the_database, _breaks_at_the_socket])
def test_failure_to_tell_costs_nobody_what_they_did(
        db, told, storage, monkeypatch, caplog, breaks):
    fine = _every_action(db, storage)
    assert not [r for r in caplog.records if "[groups]" in r.getMessage()]
    breaks(monkeypatch)
    answers = _every_action(db, storage)
    assert [a.status_code for a in answers] == [200] * len(answers)
    # The same answers but for what is new each time.
    assert [sorted(a.json()) for a in answers] == [
        sorted(a.json()) for a in fine]
    noted = [r.getMessage() for r in caplog.records
             if "[groups]" in r.getMessage()]
    assert len(noted) >= 10
    assert "@" not in "".join(noted)


def test_failure_to_tell_does_not_stop_the_next_notice(db, told, monkeypatch):
    c = _everybody(db, told)
    with ThreadPoolExecutor(1) as pool:
        monkeypatch.setattr(main, "_GROUP_NOTICE_POOLS", [pool])
        with monkeypatch.context() as broken:
            _breaks_in_the_database(broken)
            main._group_event(c.group.id, c.group.ref)
            pool.submit(int).result(30)          # it has had its turn
        assert told.live == []
        main._group_event(c.group.id, c.group.ref)
    assert told.heard("group_changed") == _of(*c.inside)


def test_a_server_that_is_stopping_still_answers(db, told, monkeypatch, caplog):
    c = _everybody(db, told)
    pool = ThreadPoolExecutor(1)
    pool.shutdown()
    monkeypatch.setattr(main, "_GROUP_NOTICE_POOLS", [pool])
    assert _talk(c.asha, c.group).status_code == 200
    assert "_group_notify_message: RuntimeError" in caplog.text


# ── After the answer ─────────────────────────────────────────────────────────

def test_nobody_waits_for_the_others_to_be_told(db, told, monkeypatch):
    """However long it takes: neither whoever did something, nor anybody else
    whose request needs the lock that all of Connect shares."""
    c = _everybody(db, told)
    free, tell = threading.Event(), main._group_told

    def slow(*args):
        assert free.wait(60)
        return tell(*args)

    monkeypatch.setattr(main, "_group_told", slow)
    try:
        with ThreadPoolExecutor(1) as pool:
            monkeypatch.setattr(main, "_GROUP_NOTICE_POOLS", [pool])
            said = _sent(_talk(c.asha, c.group))["id"]
            for call in (lambda: _answer(c.dee, c.group, "accept"),
                         lambda: _rename(c.asha, c.group, "Harris"),
                         lambda: _like(c.ben, c.group, said),
                         lambda: _remove(c.asha, c.group, c.cy)):
                assert call().status_code == 200
                assert not main._PAIR_LOCK.locked()
            assert told.live == []
            free.set()
    finally:
        free.set()
    # All of it, and in the order it happened.
    seen = [e["type"] for who, e in told.live if who == c.asha.email]
    assert seen == ["group_message", "group_changed", "group_changed",
                    "group_message_changed", "group_changed"]
    assert len(_bells(db, c.ben)) == 1
    # Cy's row about the message was written and went with him.
    assert _bells(db, c.cy) == []


def test_stopping_waits_for_what_is_queued_but_not_for_ever(monkeypatch):
    """A query whose connection has died must not hold up a deploy."""
    free, done = threading.Event(), []
    pools = [ThreadPoolExecutor(1) for _ in range(2)]
    pushes = ThreadPoolExecutor(1)
    monkeypatch.setattr(main, "_GROUP_NOTICE_POOLS", pools)
    monkeypatch.setattr(main, "_PUSH_POOL", pushes)
    monkeypatch.setattr(main, "_GROUP_NOTICE_STOP_S", 0.5)
    try:
        pools[0].submit(free.wait, 60)
        pools[0].submit(done.append, "behind the stuck one")
        pools[1].submit(time.sleep, 0.2)
        pools[1].submit(done.append, "in time")
        began = time.monotonic()
        main._stop_push_pool()
        assert time.monotonic() - began < 5
        assert done == ["in time"]
        for pool in (*pools, pushes):
            with pytest.raises(RuntimeError):
                pool.submit(int)
    finally:
        free.set()


def test_a_dead_database_connection_is_noticed():
    """Else the one thread that tells half of the groups could wait for hours."""
    options = main._engine_options("postgresql://somebody@db.example/goyo")
    assert options["connect_args"] == {
        "connect_timeout": 10, "keepalives": 1, "keepalives_idle": 30,
        "keepalives_interval": 10, "keepalives_count": 3,
        "tcp_user_timeout": 60000}
    assert options["pool_pre_ping"] and options["pool_size"] == 5
    assert main._engine_options("sqlite:///x.db") == {
        "connect_args": {"check_same_thread": False}}


def test_each_groups_notices_keep_to_one_thread(monkeypatch):
    """What puts them in order. Groups share the threads out among them."""
    taken = []
    monkeypatch.setattr(main, "_GROUP_NOTICE_POOLS", [
        SimpleNamespace(submit=lambda *a, n=n: taken.append(n))
        for n in range(2)])
    for group_id in (4, 5, 4, 5, 7):
        main._group_event(group_id, "ref")
    assert taken == [0, 1, 0, 1, 1]


# ── What it costs ────────────────────────────────────────────────────────────

def test_telling_costs_the_same_for_two_and_for_fifty(db, told):
    def queries(others):
        asha = _person(db)
        group = _made_by(db, asha)
        _fill(db, group, others)
        db.query(main.ConnectGroupMember).filter_by(
            group_id=group.id, first_message_id=None).update(
                {"first_message_id": 1})
        db.commit()
        said = _sent(_talk(asha, group))["id"]
        main._GROUP_PUSHED.clear()
        db.query(main.ConnectNotification).delete()
        db.commit()
        told.clear()
        key = _keys(asha, group)[1]["1"]
        counts = []
        for call in (lambda: _send(asha, group, _seal(key, "one")),
                     lambda: _send(asha, group, _seal(key, "two")),
                     lambda: _edit(asha, group, said, _seal(key, "three")),
                     lambda: _like(asha, group, said),
                     lambda: _delete(asha, group, said),
                     lambda: _rename(asha, group),
                     lambda: _close(asha, group)):
            main._TOKEN_VERSIONS.clear()
            counts.append(_queries(db, lambda: answers.append(call())))
        assert len(told.live) == 7 * (others + 1)
        assert len(told.pushed("group_message")) == others
        return counts

    answers = []
    assert queries(1) == queries(49)
    assert {a.status_code for a in answers} == {200}


# ── On Postgres ──────────────────────────────────────────────────────────────

@pg_only
def test_telling_is_the_same_on_postgres(PG, told, storage, monkeypatch, caplog):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db:
        for same in (
                test_message_reaches_everybody_in_the_group_and_nobody_else,
                test_message_from_somebody_blocked_tells_only_the_open_app,
                test_message_is_not_for_somebody_who_joined_after_it,
                test_message_leaves_no_bell_row_for_somebody_who_turned_the_bell_off,
                test_bell_refreshes_an_unseen_row_and_follows_a_seen_one,
                test_bell_forgets_an_invitation_once_it_is_settled,
                test_changed_message_is_told_as_their_page_shows_it_but_not_who_likes_it,
                test_invitation_sent_again_the_same_day_is_only_live,
                test_telling_costs_the_same_for_two_and_for_fifty):
            told.clear()
            same(db, told)
            main._RATE_STORES.clear()
        test_group_change_reaches_the_people_who_would_see_it(db, told, storage)
        with monkeypatch.context() as broken:
            test_failure_to_tell_does_not_stop_the_next_notice(db, told, broken)
        caplog.clear()
        with monkeypatch.context() as broken:
            test_failure_to_tell_costs_nobody_what_they_did(
                db, told, storage, broken, caplog, _breaks_in_the_database)


@pg_only
def test_telling_waits_for_the_commit_and_holds_neither_lock_nor_connection(
        PG, told, storage, monkeypatch):
    """At every event somebody else can lock the group and finds the change
    saved, and telling people takes one connection."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    pool = PG.kw["bind"].pool
    moments = []

    def look(address, payload):
        moments.append(pool.checkedout())
        with PG() as other:
            other.execute(text("SELECT id FROM connect_groups WHERE ref = :r "
                               "FOR UPDATE NOWAIT"), {"r": payload["ref"]})
            if payload["type"] == "group_message":
                assert other.query(main.ConnectGroupMessage).filter_by(
                    id=payload["message"]["id"]).count() == 1
        told.push(address, payload)

    monkeypatch.setattr(main._connect_ws, "push", look)
    with PG() as db:
        answers = _every_action(db, storage)
    assert {a.status_code for a in answers} == {200}
    assert len(told.live) > 20
    # The notice's own, and at most one each for this test's session and for the
    # request, which in production is over by then.
    assert max(moments) <= 3


@pg_only
def test_two_messages_at_once_leave_one_row_each_and_one_push(
        PG, told, monkeypatch):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as db, ThreadPoolExecutor(1) as notices:
        # One thread, as in production: it is what keeps them apart.
        monkeypatch.setattr(main, "_GROUP_NOTICE_POOLS", [notices])
        c = _everybody(db, told)
        key = _keys(c.asha, c.group)[1]["1"]
        for _ in range(3):
            notices.submit(int).result(60)       # all told so far
            db.query(main.ConnectNotification).delete()
            db.commit()
            main._GROUP_PUSHED.clear()
            told.clear()
            with ThreadPoolExecutor(6) as pool:
                sent = [f.result(60) for f in [pool.submit(
                    _send, c.asha, c.group, _seal(key, "hello"))
                    for _ in range(6)]]
            assert {a.status_code for a in sent} == {200}
            notices.submit(int).result(60)
            for person in (c.ben, c.cy):
                assert len(_bells(db, person)) == 1
            assert told.pushed("group_message") == _of(c.ben, c.cy)
            assert len(told.live) == 18
