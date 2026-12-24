"""What stays with somebody who left a group, or was taken out of it: the chat
as far as they were in it, to read and nothing more.

What it has to hold: nothing said, changed or added after they went reaches
them by any route, notice or key; they can do nothing in the group; and it ends
when they delete it, come back, or the group itself ends.

The people, groups and requests are made with the helpers of test_groups_api.py.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import contextlib
import os
import sys
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from types import SimpleNamespace

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_groups_kept.db")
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
# Fixtures among them: pytest finds those by name in this module.
from test_groups_api import (  # noqa: E402,F401
    NO_GROUP, PG, _answer, _block, _cancel, _close, _delete, _details, _drop_photo,
    _ask_key, _ask_page, _friend, _idle_maintenance, _in_group, _keys, _leave, _like, _list,
    _made_by, _mark_read, _match, _mute, _page, _person, _pg_factory,
    _remove, _rename, _reword, _send_invites, _sent, _set_photo, _set_role, _standing,
    _talk, _together, _told, _unmute, client, db, pg_only, storage)
from test_groups_deletion import (  # noqa: E402,F401
    _ask_deletion, _emptied_for, _erase, _rows_of, anywhere)
from test_groups_notify import _bells, told  # noqa: E402,F401
from test_groups_reports import (  # noqa: E402,F401
    _clean_reports, _moderate, _report, _report_group)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _delete_kept(person, group):
    return _in_group(person, "DELETE", group, "kept")


def _kept(person):
    return _list(person)["kept"]


def _texts(page):
    return [m["text"] for m in page["messages"]]


def _left(session, how="leave"):
    """A group that Ben was in, and is not any more. Something was said before
    he joined, while he was in it, and after."""
    asha = _person(session, "Asha")
    ben, cy = _friend(session, asha, "Ben"), _friend(session, asha, "Cy")
    group = _made_by(session, asha, cy)
    early = _sent(_talk(asha, group, "before Ben"))
    assert _send_invites(asha, group, [ben]).status_code == 200
    assert _answer(ben, group, "accept").status_code == 200
    hers = _sent(_talk(asha, group, "asha to ben"))
    his = _sent(_talk(ben, group, "ben to asha", reply_to_id=hers["id"]))
    assert (_leave(ben, group) if how == "leave"
            else _remove(asha, group, ben)).status_code == 200
    line = _standing(session, group, ben)["last_message_id"]
    late = _sent(_talk(asha, group, "after Ben"))
    return SimpleNamespace(group=group, asha=asha, ben=ben, cy=cy, early=early,
                           hers=hers, his=his, line=line, late=late,
                           out="left" if how == "leave" else "removed")


# ── Where it ends ────────────────────────────────────────────────────────────

@pytest.mark.parametrize("how", ["leave", "remove"])
def test_kept_chat_ends_at_the_line_that_says_so(anywhere, how):
    c = _left(anywhere, how)
    page = _page(c.ben, c.group)
    assert [m["text"] for m in page["messages"] if m["kind"] == "system"] == [
        "joined", c.out]
    assert page["messages"][-1]["id"] == c.line
    assert [m["id"] for m in page["messages"]][1:3] == [c.hers["id"],
                                                        c.his["id"]]
    assert page["has_more"] is False
    assert page["kept"] == {"name": "Skye in May", "how": c.out,
                            "left_at": _standing(anywhere, c.group,
                                                 c.ben)["left_at"]}
    # Whoever is in it is not told of any such thing.
    assert "kept" not in _page(c.asha, c.group)


def test_kept_chat_cannot_be_read_past_its_end_by_any_number(anywhere):
    c = _left(anywhere)
    for query in (f"?after={c.line}", f"?after={c.late['id'] - 1}",
                  f"?before={c.early['id'] + 1}", f"?before={c.line}&limit=1",
                  f"?before={c.late['id'] + 5}", "?limit=100"):
        page = _page(c.ben, c.group, query)
        for m in page["messages"]:
            assert _standing(anywhere, c.group, c.ben)[
                "first_message_id"] <= m["id"] <= c.line, query
        assert str(c.late["id"]) not in page["replies"]
    # Nor can one be reported, which would say that it is there.
    assert _report(c.ben, c.group, c.hers["id"]).status_code == 200
    for hidden in (c.late["id"], c.early["id"], 10 ** 8):
        answer = _report(c.ben, c.group, hidden)
        assert (answer.status_code, answer.json()["detail"]) == (
            404, "Message not found")


def test_kept_chat_gets_no_key_from_after_they_left(anywhere):
    c = _left(anywhere)
    mine = _standing(anywhere, c.group, c.ben)
    version, keys = _keys(c.ben, c.group)
    assert c.late["key_version"] == 2 and mine["last_key_version"] == 1
    assert version == 1 and set(keys) == {"1"}
    _, theirs = _keys(c.asha, c.group)
    assert theirs["1"] == keys["1"] and "2" in theirs


def test_kept_chat_never_has_a_key_made_for_it(db):
    asha = _person(db)
    ben = _friend(db, asha)
    group = _made_by(db, asha, ben)
    assert _leave(ben, group).status_code == 200
    db.query(main.ConnectGroupKey).filter_by(group_id=group.id).delete()
    db.commit()
    assert _keys(ben, group) == (1, {})
    assert db.query(main.ConnectGroupKey).filter_by(
        group_id=group.id).count() == 0


def test_somebody_who_left_before_this_was_kept_has_nothing(db):
    c = _left(db)
    db.query(main.ConnectGroupMember).filter_by(
        group_id=c.group.id, user_id=c.ben.id).update(
            {"last_message_id": None, "last_key_version": None,
             "left_name": None})
    db.commit()
    assert _kept(c.ben) == []
    for call in (_details, _ask_key, _ask_page, _delete_kept):
        assert _told(call(c.ben, c.group)) == NO_GROUP


# ── Nothing but reading ──────────────────────────────────────────────────────

# Every route of a group, by method and path: what somebody who left may do.
_READING = {("GET", "/messages"), ("POST", "/key"), ("DELETE", "/kept"),
            ("POST", "/messages/{message_id}/report")}


def _group_routes():
    start = "/api/connect/groups/{ref}"
    return sorted((method, route.path[len(start):])
                  for route in main.app.routes
                  if getattr(route, "path", "").startswith(start)
                  for method in route.methods - {"HEAD", "OPTIONS"})


@pytest.mark.parametrize("how", ["leave", "remove"])
def test_every_other_route_is_shut_to_them(db, storage, how):
    """Of all there are, so that a new one is shut until somebody says why
    not. The answer is that of a group that never was."""
    c = _left(db, how)
    calls = {
        ("GET", ""): _details,
        ("PATCH", ""): _rename,
        ("DELETE", ""): _close,
        ("POST", "/photo"): _set_photo,
        ("DELETE", "/photo"): _drop_photo,
        ("PUT", "/mute"): _mute,
        ("DELETE", "/mute"): _unmute,
        ("POST", "/invites"): lambda p, g: _send_invites(p, g, [c.cy]),
        ("DELETE", "/invites/{public_id}"): lambda p, g: _cancel(p, g, c.cy),
        ("POST", "/accept"): lambda p, g: _answer(p, g, "accept"),
        ("POST", "/decline"): lambda p, g: _answer(p, g, "decline"),
        ("POST", "/leave"): _leave,
        ("DELETE", "/members/{public_id}"): lambda p, g: _remove(p, g, c.cy),
        ("PUT", "/members/{public_id}/role"):
            lambda p, g: _set_role(p, g, c.cy, "admin"),
        ("POST", "/read"): lambda p, g: _mark_read(p, g, c.hers["id"]),
        ("POST", "/messages"): lambda p, g: _in_group(
            p, "POST", g, "messages", text="x", encrypted=True, key_version=2,
            client_id="kept-0001"),
        ("PATCH", "/messages/{message_id}"): lambda p, g: _in_group(
            p, "PATCH", g, f"messages/{c.his['id']}", text="x",
            encrypted=True, key_version=2),
        ("DELETE", "/messages/{message_id}"):
            lambda p, g: _delete(p, g, c.his["id"]),
        ("POST", "/messages/{message_id}/like"):
            lambda p, g: _like(p, g, c.hers["id"]),
        ("POST", "/report"): _report_group,
    }
    routes = {r for r in _group_routes() if r not in _READING}
    assert routes <= set(calls), routes - set(calls)
    for route in sorted(routes):
        real = calls[route](c.ben, c.group)
        made_up = calls[route](c.ben, "made-up")
        assert _told(real) == NO_GROUP, route
        assert real.content == made_up.content, route
    row = _standing(db, c.group, c.ben)
    assert (row["status"], row["last_message_id"]) == (c.out, c.line)


def test_nobody_else_can_read_it_by_the_way_opened_for_them(db):
    c = _left(db)
    dee = _friend(db, c.asha, "Dee")
    for status in ("invited", "declined", "cancelled", "left", "removed"):
        db.add(main.ConnectGroupMember(
            group_id=c.group.id, user_id=dee.id, role="member", status=status,
            first_message_id=1, first_key_version=1))
        db.commit()
        for method, path in sorted(_READING):
            path = path[1:].replace("{message_id}", str(c.hers["id"]))
            body = {"reason": "spam"} if "report" in path else {}
            assert _told(_in_group(dee, method, c.group, path, **body)
                         ) == NO_GROUP, (status, path)
        db.query(main.ConnectGroupMember).filter_by(
            group_id=c.group.id, user_id=dee.id).delete()
        db.commit()


# ── What happened to it since ────────────────────────────────────────────────

def test_changes_made_after_they_left_say_that_and_not_what(anywhere):
    c = _left(anywhere)
    anywhere.query(main.ConnectGroupMessage).filter_by(id=c.hers["id"]).update(
        {"edited_at": (datetime.now() + timedelta(seconds=5)).strftime(
            "%Y-%m-%d %H:%M:%S"), "text": "sealed-anew", "key_version": 2})
    anywhere.commit()
    assert _like(c.cy, c.group, c.his["id"]).status_code == 200
    page = _page(c.ben, c.group)
    hers, his = page["messages"][1:3]
    assert (hers["text"], hers["encrypted"], hers["key_version"],
            hers["changed_after"]) == (None, False, None, True)
    # Neither that others like it, which happened later for all we know.
    assert (his["likes"], his["liked"], "changed_after" in his) == (0, False,
                                                                    False)
    assert _delete(c.asha, c.group, c.hers["id"]).status_code == 200
    hers = _page(c.ben, c.group)["messages"][1]
    assert hers["deleted"] and hers["text"] is None
    assert "changed_after" not in hers


def test_a_change_made_before_they_left_is_shown_as_it_is(db):
    c = _left(db)
    db.query(main.ConnectGroupMessage).filter_by(id=c.hers["id"]).update(
        {"edited_at": "2026-01-01 00:00:00"})
    db.commit()
    hers = _page(c.ben, c.group)["messages"][1]
    assert hers["text"] and "changed_after" not in hers
    assert hers["edited_at"] == "2026-01-01 00:00:00"


def test_the_list_shows_it_under_the_name_it_had(anywhere):
    c = _left(anywhere, "remove")
    assert _rename(c.asha, c.group, "Without Ben").status_code == 200
    anywhere.query(main.ConnectGroup).filter_by(id=c.group.id).update(
        {"photo_url": "/uploads/new.jpg"})
    anywhere.commit()
    ((kept),) = _kept(c.ben)
    last = kept.pop("last_message")
    assert kept == {"ref": c.group.ref, "name": "Skye in May",
                    "how": "removed", "left_at": last["created_at"]}
    assert (last["id"], last["text"], last["mine"]) == (c.line, "removed", True)
    assert _list(c.ben)["groups"] == [] and _kept(c.asha) == []


def test_nobody_is_told_anything_after_they_left(db, told):
    c = _left(db)
    told.clear()
    before = len(_bells(db, c.ben))
    _sent(_talk(c.asha, c.group))
    assert _delete(c.asha, c.group, c.hers["id"]).status_code == 200
    assert _rename(c.asha, c.group, "Without Ben").status_code == 200
    assert _like(c.cy, c.group, c.his["id"]).status_code == 200
    assert c.ben.email not in {who for who, _ in told.live}
    assert all(c.ben.email not in emails for emails, _, _ in told.pushes)
    assert len(_bells(db, c.ben)) == before


# ── How it ends ──────────────────────────────────────────────────────────────

def test_kept_chat_can_be_deleted_and_that_is_final(anywhere):
    c = _left(anywhere)
    assert _told(_delete_kept(c.ben, c.group)) == (200, {"ok": True})
    assert _kept(c.ben) == []
    assert _told(_delete_kept(c.ben, c.group)) == NO_GROUP
    assert _told(_ask_key(c.ben, c.group)) == NO_GROUP
    # Of the group nothing went, and they can be asked back.
    assert _page(c.asha, c.group)["messages"][-1]["id"] == c.late["id"]
    assert _send_invites(c.asha, c.group, [c.ben]).status_code == 200


def test_it_cannot_be_deleted_by_somebody_who_is_in_the_group(db):
    c = _left(db)
    assert _told(_delete_kept(c.cy, c.group)) == NO_GROUP
    assert _list(c.cy)["groups"]


@pytest.mark.parametrize("answer", [None, "decline", "cancel"])
def test_it_stays_while_they_are_asked_back_and_if_they_do_not_come(
        anywhere, answer):
    c = _left(anywhere)
    before = _page(c.ben, c.group)
    assert _send_invites(c.asha, c.group, [c.ben]).status_code == 200
    if answer == "decline":
        assert _answer(c.ben, c.group, "decline").status_code == 200
    elif answer == "cancel":
        assert _cancel(c.asha, c.group, c.ben).status_code == 200
    assert _page(c.ben, c.group) == before
    listed = _list(c.ben)
    assert [k["ref"] for k in listed["kept"]] == [c.group.ref]
    assert len(listed["invitations"]) == (0 if answer else 1)
    assert set(_keys(c.ben, c.group)[1]) == {"1"}


def test_deleting_it_leaves_an_open_invitation_alone(db):
    c = _left(db)
    assert _send_invites(c.asha, c.group, [c.ben]).status_code == 200
    assert _delete_kept(c.ben, c.group).status_code == 200
    assert len(_list(c.ben)["invitations"]) == 1
    assert _answer(c.ben, c.group, "accept").status_code == 200


def test_coming_back_starts_afresh(anywhere):
    c = _left(anywhere)
    assert _send_invites(c.asha, c.group, [c.ben]).status_code == 200
    assert _answer(c.ben, c.group, "accept").status_code == 200
    page = _page(c.ben, c.group)
    assert _texts(page) == ["joined"] and "kept" not in page
    assert _kept(c.ben) == []
    row = _standing(anywhere, c.group, c.ben)
    assert (row["last_message_id"], row["last_key_version"], row["left_name"],
            row["left_at"]) == (None, None, None, None)
    # And leaving again keeps this time only.
    assert _leave(c.ben, c.group).status_code == 200
    assert _texts(_page(c.ben, c.group)) == ["joined", "left"]


def test_closing_the_group_ends_it_for_them_too(db, told):
    c = _left(db)
    told.clear()
    assert _close(c.asha, c.group).status_code == 200
    assert c.ben.email in told.heard("group_changed")
    assert _kept(c.ben) == [] and _told(_ask_key(c.ben, c.group)) == NO_GROUP


def _emptied(session):
    """A group that all three left, Asha last, with an invitation still open."""
    c = _left(session)
    c.dee = _friend(session, c.asha, "Dee")
    assert _send_invites(c.asha, c.group, [c.dee]).status_code == 200
    assert _leave(c.cy, c.group).status_code == 200
    assert _leave(c.asha, c.group).status_code == 200
    return c


def test_a_group_everybody_left_can_be_read_for_a_month(anywhere, told):
    c = _emptied(anywhere)
    assert _list(c.dee) == {"groups": [], "invitations": [], "kept": []}
    assert _told(_answer(c.dee, c.group, "accept")) == NO_GROUP
    assert _bells(anywhere, c.dee, "group_invite") == []
    for person in (c.asha, c.ben, c.cy):
        assert _page(person, c.group)["kept"]["how"] == "left"
    _emptied_for(anywhere, c.group, days=29, hours=23)
    assert main.erase_closed_groups(anywhere) == 0
    assert _texts(_page(c.ben, c.group))[0] == "joined"
    _emptied_for(anywhere, c.group, days=30, minutes=1)
    assert main.erase_closed_groups(anywhere) == 1
    assert _rows_of(anywhere, c.group) == 0
    assert _kept(c.ben) == []


def test_a_group_nobody_is_in_goes_with_the_last_copy_of_it(db, storage):
    c = _emptied(db)
    for person in (c.asha, c.ben):
        assert _delete_kept(person, c.group).status_code == 200
    assert _rows_of(db, c.group) > 0
    assert _delete_kept(c.cy, c.group).status_code == 200
    assert _rows_of(db, c.group) == 0


def test_erasing_the_last_member_leaves_the_others_their_copies(anywhere, told):
    c = _left(anywhere)
    assert _leave(c.cy, c.group).status_code == 200
    _ask_deletion(c.asha)
    _erase(anywhere, c.asha)
    page = _page(c.ben, c.group)
    hers = next(m for m in page["messages"] if m["id"] == c.hers["id"])
    assert (hers["deleted"], hers["text"], hers["sender"]) == (True, None, None)
    row = anywhere.query(main.ConnectGroup).filter_by(id=c.group.id).one()
    assert row.emptied_at and row.closed_at is None


def test_erasing_whoever_kept_the_last_copy_erases_the_group(db, storage):
    c = _emptied(db)
    for person in (c.asha, c.cy):
        assert _delete_kept(person, c.group).status_code == 200
    _ask_deletion(c.ben)
    _erase(db, c.ben)
    assert _rows_of(db, c.group) == 0


# ── Blocks and names ─────────────────────────────────────────────────────────

def test_somebody_they_blocked_is_hidden_in_it_as_in_any_chat(db):
    c = _left(db)
    _block(db, c.ben, c.asha)
    assert _reword(c.asha, c.group, c.hers["id"]).status_code == 200
    hers = _page(c.ben, c.group)["messages"][1]
    assert hers["hidden"] and hers["text"] is None and hers["sender"] is None
    # Nor when she last touched it, which was after they left.
    assert hers["edited_at"] is None


def test_a_bad_name_goes_from_kept_chats_though_the_group_has_another(db):
    c = _left(db)
    assert _report_group(c.cy, c.group).status_code == 200
    report = db.query(main.SafetyReport.id).filter_by(
        group_id=c.group.id).scalar()
    for name in ("Worse taste", "Group"):
        assert _rename(c.asha, c.group, name).status_code == 200
    lines = len(_page(c.asha, c.group)["messages"])
    answer = _moderate(c.group, "reset-name", report)
    assert answer.status_code == 200 and answer.json()["changed"], answer.text
    assert _kept(c.ben)[0]["name"] == "Group"
    # The group's own name was not touched, so nothing is said there.
    assert len(_page(c.asha, c.group)["messages"]) == lines
    assert not _moderate(c.group, "reset-name", report).json()["changed"]


def test_somebody_who_came_back_reads_on_whatever_an_older_release_left(db):
    """One from before chats were kept lets them back in and leaves the end of
    their old copy standing."""
    c = _left(db)
    end = _standing(db, c.group, c.ben)["last_message_id"]
    assert _send_invites(c.asha, c.group, [c.ben]).status_code == 200
    assert _answer(c.ben, c.group, "accept").status_code == 200
    db.query(main.ConnectGroupMember).filter_by(
        group_id=c.group.id, user_id=c.ben.id).update({"last_message_id": end})
    db.commit()
    said = _sent(_talk(c.asha, c.group, "welcome back"))
    assert _page(c.ben, c.group)["messages"][-1]["id"] == said["id"]
    assert _like(c.ben, c.group, said["id"]).status_code == 200


# ── At the same moment ───────────────────────────────────────────────────────

@pg_only
def test_what_is_sent_as_they_leave_opens_or_is_not_theirs(PG, monkeypatch):
    """Never one that they are shown and have no key for, nor one after the
    line that says they left."""
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as session:
        asha = _person(session)
        ben = _friend(session, asha)
        for leaves_first in (True, False) * 2:
            group = _made_by(session, asha, ben)
            _keys(asha, group)
            calls = [lambda: _leave(ben, group), lambda: _talk(asha, group)]
            with monkeypatch.context() as racing:
                answers = _together(
                    racing, *(calls if leaves_first else calls[::-1]),
                    at="_group_for")
            assert 200 in {a.status_code for a in answers}
            messages = _page(ben, group)["messages"]
            keys = _keys(ben, group)[1]
            assert messages[-1]["text"] == "left"
            assert messages[-1]["id"] == _standing(
                session, group, ben)["last_message_id"]
            assert all(m["kind"] == "system" or str(m["key_version"]) in keys
                       for m in messages)


@pg_only
@pytest.mark.parametrize("other", ["the other copy", "an erasure", "the sweep"])
@pytest.mark.parametrize("first", ["copy", "other"])
def test_the_last_copies_going_at_once_take_the_group(PG, monkeypatch, storage,
                                                      other, first):
    monkeypatch.setattr(main, "SessionLocal", PG)
    with PG() as session:
        c = _emptied(session)
        assert _delete_kept(c.cy, c.group).status_code == 200
        if other == "an erasure":
            _ask_deletion(c.asha)
        elif other == "the sweep":
            _emptied_for(session, c.group, days=31)

        def does():
            if other == "the other copy":
                return _delete_kept(c.asha, c.group).status_code
            with PG() as mine:
                if other == "an erasure":
                    return _erase(mine, c.asha)["users"]
                return main.erase_closed_groups(mine)

        def copy():
            return _delete_kept(c.ben, c.group).status_code

        # One waits for the other, or the sweep passes over a group in use.
        monkeypatch.setattr(main, "_PAIR_LOCK", contextlib.nullcontext())
        calls = (copy, does) if first == "copy" else (does, copy)
        with ThreadPoolExecutor(2) as pool:
            gone = [f.result(60) for f in [pool.submit(f) for f in calls]]
        assert gone[calls.index(copy)] in ((200, 404) if other == "the sweep"
                                           else (200,))
        if other == "the sweep":
            main.erase_closed_groups(session)
        assert _rows_of(session, c.group) == 0
