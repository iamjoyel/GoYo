"""The admin support inbox: the thread record, the list, and one conversation.

What this file exists to pin down, in order of how easily each is lost:

1. **`support_threads` rows are lazy and never backfilled.** A conversation
   with no row is Open and unassigned. Every status read and every status
   filter therefore has to go through `COALESCE(status, 'Open')` -- filter on
   the column itself and "Open" quietly returns nothing but the handful of
   threads somebody has already touched, while the operator reads an empty
   queue as "no work". Neither listing nor reading may create a row.
2. **The list carries no messages and runs no per-thread query.** That pair is
   the entire rebuild: the old endpoint did `db.query(SupportMessage).all()`
   -- every message ever sent, with no limit -- assembled every conversation
   with its full history into one response, and then ran one `users` lookup
   per thread, all of it polled every 30 seconds. The statement counter below
   is the part that keeps it that way, because a correlated subquery or a loop
   over the page would still return the right answer.
3. `waiting` and `counts` are whole-table, not whole-page, so the page header
   keeps meaning what it meant before pagination existed.

Same database hazard as test_admin_feedback.py: other modules import `main`
bare, so a full-suite run must set GOYO_DATABASE_URL in the shell before pytest
starts. The guard below only protects a solo run of this file. The scratch
database is also shared within a run, so nothing here asserts an absolute
table-wide number -- the whole-table claims are checked as "the same number
whatever page you ask for" and against a direct count, and the ordering claims
use 2027 timestamps so this file's cohort sorts above anything another module
left behind.
"""
import os
import sys
from datetime import datetime

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_support.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pytest  # noqa: E402
from sqlalchemy import event, inspect  # noqa: E402

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

_ADMIN_EMAIL = "support_inbox_admin@test.com"
_ASSIGNEE_A = "zsupp_admin_a@test.com"
_ASSIGNEE_B = "zsupp_admin_b@test.com"

# Every cohort message is dated in 2027, so the cohort occupies the top of the
# list however much support traffic another module has already left in the
# shared scratch database.
_ALPHA = "zsupp_alpha@test.com"
_BETA = "zsupp.beta+tag@test.com"   # a dot and a plus, to prove the path param
_GAMMA = "zsupp_gamma@test.com"
_DELTA = "zsupp_delta@test.com"
# Newest-first, which is what an unparameterised request must return.
_NEWEST_FIRST = [_ALPHA, _BETA, _GAMMA, _DELTA]

# In an OLDER message of every cohort thread. The list must never contain it:
# only the newest message's text may appear, as the preview.
_HIDDEN = "ZsuppBuriedHistory"

_BUILT = False


def teardown_module(module):
    """Only ever removes the scratch path this file invented."""
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── Helpers ──────────────────────────────────────────────────────────────────

def _headers():
    """Bearer token of an Active Admin, which is what AccessGuard wants."""
    _user(_ADMIN_EMAIL, "supportinbox", role="Admin")
    return {"Authorization": f"Bearer {main.create_session_token(_ADMIN_EMAIL, amr='otp')}"}


def _user(email, user_name, role="User", status="Active"):
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == email).first():
            db.add(main.User(user_name=user_name, email=email, role=role,
                             status=status))
            db.commit()
    finally:
        db.close()


def _message(email, sender, text, created_at, read):
    db = main.SessionLocal()
    try:
        db.add(main.SupportMessage(user_email=email, sender=sender, text=text,
                                   created_at=created_at, read=read))
        db.commit()
    finally:
        db.close()


def _thread_row(email, **fields):
    """A support_threads row written straight into the database.

    Direct insert rather than the PATCH endpoint: that endpoint is task 7 and
    does not exist yet, and these fixtures need rows whose absence is as
    load-bearing as their presence.
    """
    db = main.SessionLocal()
    try:
        db.merge(main.SupportThread(user_email=email, **fields))
        db.commit()
    finally:
        db.close()


def _thread_rows():
    """Every support_threads row, as {address: status}."""
    db = main.SessionLocal()
    try:
        return {r.user_email: r.status
                for r in db.query(main.SupportThread).all()}
    finally:
        db.close()


def _cohort():
    """Four conversations, each differing from its neighbours in more than one
    way, so a lookup that reads the wrong column cannot still look right.

    alpha  no thread row, one unread question        -> Open, unassigned
    beta   dot+plus address, a reply is the newest   -> Resolved, assignee A
    gamma  no users row at all, one unread question  -> Open, assignee B
    delta  an UNREAD SUPPORT reply, no unread user   -> Open, unassigned
    """
    global _BUILT
    if _BUILT:
        return
    _user(_ALPHA, "Zsupp Alpha")
    _user(_BETA, "Zsupp Beta")
    _user(_DELTA, "Zsupp Delta")
    # gamma deliberately has no users row: user_name must fall back to the
    # address rather than coming back null and rendering as a blank line.
    for address in (_ASSIGNEE_A, _ASSIGNEE_B):
        _user(address, address.split("@")[0], role="Admin")

    _message(_ALPHA, "user", f"{_HIDDEN} alpha", "2027-01-05T08:00:00", True)
    _message(_ALPHA, "user", "alpha is still waiting", "2027-01-05T09:00:00",
             False)

    _message(_BETA, "user", f"{_HIDDEN} beta", "2027-01-04T08:00:00", True)
    _message(_BETA, "support", "beta was answered", "2027-01-04T09:00:00",
             False)

    _message(_GAMMA, "user", f"{_HIDDEN} gamma", "2027-01-03T08:00:00", True)
    _message(_GAMMA, "user", "gamma is still waiting", "2027-01-03T09:00:00",
             False)

    # Both of delta's messages are older than everyone else's, and the newest
    # is an unread SUPPORT message: unread counts unread USER messages only, so
    # delta's count is 0 even though the row's `read` is False.
    _message(_DELTA, "user", f"{_HIDDEN} delta", "2027-01-02T08:00:00", True)
    _message(_DELTA, "support", "delta was answered", "2027-01-02T09:00:00",
             False)

    _thread_row(_BETA, status="Resolved", assignee_email=_ASSIGNEE_A,
                resolved_at="2027-01-04T09:30:00",
                updated_at="2027-01-04T09:30:00")
    _thread_row(_GAMMA, status="Open", assignee_email=_ASSIGNEE_B,
                updated_at="2027-01-03T09:30:00")
    # alpha and delta get NO row on purpose. They are the COALESCE test.
    _BUILT = True


def _list(**params) -> dict:
    _cohort()
    params.setdefault("page_size", 100)
    res = client.get("/api/admin/support", params=params, headers=_headers())
    assert res.status_code == 200, res.text
    return res.json()


def _addresses(body: dict) -> list:
    return [t["email"] for t in body["threads"]]


def _cohort_only(body: dict) -> list:
    """The cohort's four addresses, in the order they came back.

    Named explicitly rather than matched on a prefix: beta's address starts
    `zsupp.`, not `zsupp_`, and a prefix test silently dropped it -- which
    made the status filter look right while returning nothing.
    """
    return [a for a in _addresses(body) if a in set(_NEWEST_FIRST)]


def _by_address(body: dict) -> dict:
    return {t["email"]: t for t in body["threads"]}


def _detail(email: str):
    _cohort()
    return client.get(f"/api/admin/support/{email}", headers=_headers())


class _Counter:
    """Counts the SQL statements one request issues.

    A list endpoint that loops over the page returns exactly the right answer
    -- the only thing that tells the two apart is how many statements it took,
    which is why this is a test and not a review note.
    """

    def __init__(self):
        self.statements = []

    def __enter__(self):
        event.listen(main.engine, "before_cursor_execute", self._record)
        return self

    def __exit__(self, *exc):
        event.remove(main.engine, "before_cursor_execute", self._record)
        return False

    def _record(self, conn, cursor, statement, parameters, context, many):
        self.statements.append(statement)

    def __len__(self):
        return len(self.statements)


# ── The thread record ───────────────────────────────────────────────────────

def test_the_support_threads_table_exists_after_startup():
    assert "support_threads" in inspect(main.engine).get_table_names()
    declared = {c.name for c in main.SupportThread.__table__.columns}
    actual = {c["name"] for c in inspect(main.engine).get_columns(
        "support_threads")}
    assert not declared - actual, (
        f"support_threads is missing {sorted(declared - actual)}")


def test_the_thread_is_keyed_on_one_row_per_traveller():
    """One open-ended conversation per person, which is the assumption
    SupportMessage already makes. A second row for the same address would give
    the LEFT JOIN two statuses to choose from and duplicate the thread in the
    list."""
    primary = [c.name for c in main.SupportThread.__table__.primary_key]
    assert primary == ["user_email"]


def test_the_statuses_are_open_and_resolved_with_open_first():
    """"Open" is also what an absent row means, so it is the default and the
    first entry -- a vocabulary whose first entry is not the implicit one is
    how a default drifts away from what the database actually holds."""
    assert main.SUPPORT_STATUSES == ("Open", "Resolved")
    assert main.SupportThread.__table__.c.status.default.arg == "Open"


def test_support_threads_is_not_in_the_additive_list():
    """It is a brand-new TABLE, which create_all does create. An additive
    column entry for it would ALTER a table that may not exist yet."""
    tables = {t for t, _c, _s, _p in main._ADDITIVE_COLUMNS}
    assert "support_threads" not in tables


# ── The lazy rule ───────────────────────────────────────────────────────────

def test_a_conversation_with_no_thread_row_reads_as_open_and_unassigned():
    """The COALESCE, seen from the outside. alpha and delta have no row."""
    rows = _thread_rows()
    assert _ALPHA not in rows and _DELTA not in rows, \
        "the fixture is supposed to leave these two untouched"

    threads = _by_address(_list())
    for address in (_ALPHA, _DELTA):
        assert threads[address]["status"] == "Open", (
            f"{address} has no support_threads row and came back as "
            f"{threads[address]['status']!r} -- an absent row means Open")
        assert threads[address]["assignee_email"] is None


def test_filtering_by_open_includes_the_conversations_nobody_has_touched():
    """The failure this whole file is shaped around: filter on the column
    instead of COALESCE(status,'Open') and Open returns only the threads
    somebody already assigned, which the operator reads as an empty queue."""
    found = _cohort_only(_list(status="Open"))
    assert _ALPHA in found and _DELTA in found, (
        "status=Open dropped the conversations with no thread row -- the "
        "filter is missing COALESCE(status, 'Open')")
    assert _BETA not in found, "beta is Resolved"


def test_listing_creates_no_thread_rows():
    before = _thread_rows()
    _list()
    _list(status="Open")
    assert _thread_rows() == before, \
        "listing wrote a support_threads row; rows are lazy, never backfilled"


def test_reading_a_conversation_creates_no_thread_row():
    before = _thread_rows()
    assert _detail(_ALPHA).status_code == 200
    assert _thread_rows() == before, \
        "reading wrote a support_threads row; rows appear only on a write"


# ── The list: shape ─────────────────────────────────────────────────────────

def test_the_list_carries_no_messages_at_all():
    body = _list()
    assert "messages" not in body
    for thread in body["threads"]:
        assert "messages" not in thread, (
            "a thread summary still carries its history -- the response is "
            "back to scaling with total message volume")


def test_only_the_newest_message_reaches_the_response():
    _cohort()
    res = client.get("/api/admin/support", params={"page_size": 100},
                     headers=_headers())
    assert res.status_code == 200, res.text
    assert _HIDDEN not in res.text, (
        f"{_HIDDEN!r} is in an older message of every cohort thread and came "
        f"back in the list -- the full history is still being sent")


def test_the_preview_is_the_newest_messages_text():
    threads = _by_address(_list())
    assert threads[_ALPHA]["preview"] == "alpha is still waiting"
    # beta's newest is the support reply, not the traveller's question.
    assert threads[_BETA]["preview"] == "beta was answered"


def test_last_at_is_the_newest_messages_time():
    threads = _by_address(_list())
    assert threads[_ALPHA]["last_at"] == "2027-01-05T09:00:00"
    assert threads[_DELTA]["last_at"] == "2027-01-02T09:00:00"


def test_threads_are_ordered_by_last_activity_newest_first():
    assert _cohort_only(_list()) == _NEWEST_FIRST


def test_unread_counts_unread_user_messages_only():
    threads = _by_address(_list())
    assert threads[_ALPHA]["unread"] == 1
    assert threads[_GAMMA]["unread"] == 1
    # A sent reply is `read=False` until the traveller opens it. Counting it
    # here would put every answered conversation back in the waiting pile.
    assert threads[_DELTA]["unread"] == 0, (
        "an unread SUPPORT message was counted -- unread means questions "
        "waiting on a reply")
    assert threads[_BETA]["unread"] == 0


def test_user_name_comes_from_users_and_falls_back_to_the_address():
    threads = _by_address(_list())
    assert threads[_ALPHA]["user_name"] == "Zsupp Alpha"
    # gamma has no users row; a null here renders as a blank line in the list.
    assert threads[_GAMMA]["user_name"] == _GAMMA


# ── The list: paging, filters and the whole-table numbers ───────────────────

def test_the_page_is_one_page_and_total_is_the_whole_match():
    body = _list(page_size=2, status="Open")
    assert len(body["threads"]) == 2
    assert body["page"] == 1 and body["page_size"] == 2
    assert body["total"] >= 3, "alpha, gamma and delta are all Open"
    assert body["total"] > len(body["threads"]), \
        "total is the size of the match, not the size of the page"


def test_page_two_continues_where_page_one_stopped():
    first = _list(page_size=2)
    second = _list(page=2, page_size=2)
    assert second["page"] == 2
    assert not set(_addresses(first)) & set(_addresses(second)), \
        "a thread landed on both pages"
    assert _addresses(first) + _addresses(second) == _addresses(
        _list(page_size=4))


def test_page_size_is_clamped_to_one_through_a_hundred():
    assert _list(page_size=0)["page_size"] == 1
    assert _list(page_size=-5)["page_size"] == 1
    assert _list(page_size=5000)["page_size"] == 100, (
        "an uncapped page_size is the unbounded response the rebuild removed, "
        "asked for politely")
    assert len(_list(page_size=5000)["threads"]) <= 100


def test_page_below_one_is_clamped_rather_than_offsetting_backwards():
    assert _list(page=0)["page"] == 1
    assert _addresses(_list(page=0)) == _addresses(_list(page=1))


def test_the_status_filter_narrows_the_match():
    resolved = _list(status="Resolved")
    assert _cohort_only(resolved) == [_BETA]
    assert resolved["total"] == len(resolved["threads"]), \
        "total must describe the filtered match"


def test_the_assignee_filter_narrows_the_match():
    assert _cohort_only(_list(assignee=_ASSIGNEE_A)) == [_BETA]
    assert _cohort_only(_list(assignee=_ASSIGNEE_B)) == [_GAMMA]


def test_waiting_and_counts_are_whole_table_not_whole_page():
    """The page header has always said how many conversations are waiting. If
    pagination quietly turned that into "waiting on this page", the number
    shrinks as the admin pages forward and nothing says so."""
    whole = _list(page_size=100)
    paged = _list(page_size=1)
    assert len(paged["threads"]) == 1
    assert paged["waiting"] == whole["waiting"]
    assert paged["counts"] == whole["counts"]


def test_waiting_is_conversations_with_a_question_waiting_on_a_reply():
    # Per conversation since case conversations (case-support): a traveller
    # waiting in their general thread and in a case is two.
    db = main.SessionLocal()
    try:
        expected = (db.query(main.SupportMessage.user_email,
                             main.SupportMessage.conversation_id)
                    .filter(main.SupportMessage.sender == "user",
                            main.SupportMessage.read == False)  # noqa: E712
                    .distinct().count())
    finally:
        db.close()
    assert _list()["waiting"] == expected


def test_waiting_ignores_the_filter_so_the_header_keeps_its_meaning():
    assert _list(status="Resolved")["waiting"] == _list()["waiting"]


def test_counts_hold_every_status_even_at_zero():
    counts = _list()["counts"]
    assert set(counts) == set(main.SUPPORT_STATUSES), (
        "a missing key has to be read as 'none', and a count that is absent "
        "rather than zero is the shape that gets rendered as a blank chip")
    assert counts["Resolved"] >= 1
    assert counts["Open"] == _list(status="Open")["total"]


def test_counts_put_the_untouched_conversations_under_open():
    """The COALESCE again, this time in the counts: group by the raw column
    and every thread with no row lands under a null key and disappears from
    the chips, so the chips and the list disagree."""
    counts = _list()["counts"]
    assert counts["Open"] + counts["Resolved"] == _list()["total"], \
        "the status counts do not add up to the unfiltered total"


# ── The list: the query count ───────────────────────────────────────────────

def test_the_list_runs_a_fixed_number_of_statements_whatever_the_page_holds():
    """The N+1 that is the other half of the problem: the old endpoint ran one
    `users` lookup per thread. A join costs the same for 4 threads as for 1; a
    loop costs three more."""
    _cohort()
    _headers()        # the admin row and its token, outside the measurement

    with _Counter() as one:
        client.get("/api/admin/support", params={"page_size": 1},
                   headers=_headers())
    with _Counter() as four:
        client.get("/api/admin/support", params={"page_size": 4},
                   headers=_headers())

    assert len(one) == len(four), (
        f"a page of 1 took {len(one)} statements and a page of 4 took "
        f"{len(four)} -- the endpoint is querying per thread:\n"
        + "\n".join(four.statements))


def test_the_list_runs_no_more_than_a_handful_of_statements():
    """Named so the budget is a decision rather than whatever it happens to
    be: the page, its previews, the total, `waiting` and the counts."""
    _cohort()
    _headers()
    with _Counter() as counter:
        client.get("/api/admin/support", params={"page_size": 100},
                   headers=_headers())
    assert len(counter) <= 8, (
        f"{len(counter)} statements for one list:\n"
        + "\n".join(counter.statements))


# ── One conversation ────────────────────────────────────────────────────────

def test_a_conversation_comes_back_with_its_thread_and_its_messages():
    body = _detail(_ALPHA).json()
    assert body["thread"]["email"] == _ALPHA
    assert body["thread"]["status"] == "Open"
    assert body["thread"]["assignee_email"] is None
    assert [m["text"] for m in body["messages"]] == [
        f"{_HIDDEN} alpha", "alpha is still waiting"], \
        "messages come back oldest first, newest last, as a transcript reads"


def test_a_conversation_carries_the_thread_record_when_there_is_one():
    body = _detail(_BETA).json()
    assert body["thread"]["status"] == "Resolved"
    assert body["thread"]["assignee_email"] == _ASSIGNEE_A
    assert body["thread"]["resolved_at"] == "2027-01-04T09:30:00"


def test_an_address_with_a_plus_and_a_dot_round_trips_through_the_path():
    """`+` is a space in a query string but a literal in a path, and an
    address is full of characters a path param could mangle. beta's address
    has both, and the thread that comes back has to be beta's."""
    res = _detail(_BETA)
    assert res.status_code == 200, res.text
    assert res.json()["thread"]["email"] == _BETA
    assert any(m["text"] == "beta was answered"
               for m in res.json()["messages"])


def test_an_address_with_no_messages_and_no_thread_row_is_a_404():
    assert _detail("zsupp_nobody_at_all@test.com").status_code == 404


def test_a_thread_row_with_no_messages_is_still_a_conversation():
    """Resolving a conversation and then purging the traveller's data leaves
    the row behind. A 404 there would mean the admin cannot see what they are
    looking at, while the list still shows it."""
    address = "zsupp_rowonly@test.com"
    _cohort()
    _thread_row(address, status="Resolved", updated_at="2027-01-01T00:00:00")
    res = client.get(f"/api/admin/support/{address}", headers=_headers())
    assert res.status_code == 200, res.text
    assert res.json()["messages"] == []
    assert res.json()["thread"]["status"] == "Resolved"


def test_a_long_conversation_is_capped_and_keeps_the_newest():
    """Unbounded was the bug. The cap keeps the END of the transcript, because
    the question being answered is at the bottom, not the top.

    So the cap is "order descending, take 200, then reverse", not "order
    ascending, take 200" -- the second returns the right number of messages
    and hides everything recent, which is the opposite of what a cap is for.
    """
    address = "zsupp_long@test.com"
    _cohort()
    db = main.SessionLocal()
    try:
        total = main.SUPPORT_MESSAGE_MAX + 5
        for i in range(total):
            db.add(main.SupportMessage(
                user_email=address, sender="user", text=f"message {i:04d}",
                # 2026, so this fixture stays below the cohort and cannot
                # disturb the ordering and paging assertions above. Minutes
                # as well as seconds because 205 messages overrun a minute,
                # and these are compared as strings.
                created_at=f"2026-02-01T00:{i // 60:02d}:{i % 60:02d}",
                read=True))
        db.commit()
    finally:
        db.close()

    body = client.get(f"/api/admin/support/{address}",
                      headers=_headers()).json()
    texts = [m["text"] for m in body["messages"]]
    assert len(texts) == main.SUPPORT_MESSAGE_MAX
    assert texts == sorted(texts), "a conversation reads oldest first"
    assert texts[-1] == f"message {total - 1:04d}", \
        "the newest message is missing -- the cap kept the wrong end"
    assert "message 0000" not in texts, \
        "the oldest message survived a cap that is meant to drop it"
    assert texts[0] == f"message {total - main.SUPPORT_MESSAGE_MAX:04d}"


# ── Route order ─────────────────────────────────────────────────────────────

def test_the_literal_reply_route_is_not_swallowed_by_the_address_route():
    """An address is just a path segment, so `/api/admin/support/reply` is a
    perfectly good `{email}`. Every literal route under this prefix has to be
    declared above the address one, and this is what notices when a new one
    is added below it."""
    address = "zsupp_routeorder@test.com"
    _cohort()
    # A real conversation to answer. Reply refuses an address that has never
    # written in (audit 2026-11-07, A7) -- this test is about which ROUTE the
    # path resolves to, so it needs a reply that would succeed on its merits,
    # or a 404 from the guard would look exactly like the address route having
    # swallowed the literal one.
    # Dated in the PAST, unlike this file's 2027 cohort: the reply below is
    # stamped with the real clock, so a 2027 question would sort after its
    # own answer and the transcript assertion would read backwards.
    _message(address, "user", "does the route still resolve?",
             "2026-01-01T08:00:00", False)
    res = client.post("/api/admin/support/reply",
                      json={"email": address, "text": "still routed"},
                      headers=_headers())
    assert res.status_code == 200, res.text
    assert res.json()["status"] == "sent"
    body = client.get(f"/api/admin/support/{address}",
                      headers=_headers()).json()
    assert [m["text"] for m in body["messages"]] == [
        "does the route still resolve?", "still routed"]


def test_an_admin_token_is_required():
    assert client.get("/api/admin/support").status_code in (401, 403)
    assert client.get(f"/api/admin/support/{_ALPHA}").status_code in (401, 403)


def test_the_reply_endpoint_still_marks_the_questions_read():
    """Reply is untouched by this rebuild, and the unread count the list
    reports is the same one it clears."""
    address = "zsupp_replyread@test.com"
    _cohort()
    _message(address, "user", "a question", datetime.now().isoformat(), False)
    assert _by_address(_list())[address]["unread"] == 1
    res = client.post("/api/admin/support/reply",
                      json={"email": address, "text": "an answer"},
                      headers=_headers())
    assert res.status_code == 200, res.text
    assert _by_address(_list())[address]["unread"] == 0


# ── Resolve and assign ──────────────────────────────────────────────────────

def _patch(email, **payload):
    """PATCH one conversation. Keyword arguments become the body, so a test
    can send `assignee_email=None` and mean the explicit null that unassigns,
    which is not the same as leaving the field out."""
    _cohort()
    return client.patch(f"/api/admin/support/{email}", json=payload,
                        headers=_headers())


def _thread_record(email):
    """One support_threads row as a plain dict, or None when there is none.

    Read straight from the database rather than through the endpoint: "no row
    at all" and "a row that happens to say Open" are the same thing to a
    reader and completely different to the purge sweep and the COALESCE.
    """
    db = main.SessionLocal()
    try:
        r = (db.query(main.SupportThread)
             .filter(main.SupportThread.user_email == email).first())
        if r is None:
            return None
        return {"status": r.status, "assignee_email": r.assignee_email,
                "resolved_at": r.resolved_at, "updated_at": r.updated_at}
    finally:
        db.close()


def _audits(action: str) -> list:
    db = main.SessionLocal()
    try:
        return [(a.actor, a.target, a.detail) for a in db.query(main.AuditLog)
                .filter(main.AuditLog.action == action)
                .order_by(main.AuditLog.id.asc()).all()]
    finally:
        db.close()


def test_patch_refuses_a_status_outside_the_vocabulary():
    """SUPPORT_STATUSES is the whole vocabulary. A status the list cannot
    filter on and the counts have no key for is a row the page can never show
    again, so it is refused at the door rather than stored."""
    res = _patch(_ALPHA, status="Pending")
    assert res.status_code == 400, res.text
    assert _thread_record(_ALPHA) is None, \
        "a refused patch still created a row"


def test_resolving_stamps_resolved_at():
    address = "zsupp_resolve@test.com"
    _message(address, "user", "please close me", "2027-01-06T08:00:00", False)
    res = _patch(address, status="Resolved")
    assert res.status_code == 200, res.text
    row = _thread_record(address)
    assert row["status"] == "Resolved"
    assert row["resolved_at"], "Resolved with no resolved_at stamp"


def test_reopening_clears_resolved_at():
    """Or a reopened conversation still reads as closed to anything counting
    resolutions -- the stamp has to come off, not merely be ignored."""
    address = "zsupp_reopen@test.com"
    _message(address, "user", "not finished", "2027-01-06T08:00:00", False)
    assert _patch(address, status="Resolved").status_code == 200
    assert _thread_record(address)["resolved_at"]

    res = _patch(address, status="Open")
    assert res.status_code == 200, res.text
    row = _thread_record(address)
    assert row["status"] == "Open"
    assert row["resolved_at"] is None, \
        "reopening left the resolved_at stamp behind"
    assert res.json()["thread"]["resolved_at"] is None


def test_the_assignee_must_be_an_active_admin():
    address = "zsupp_assign@test.com"
    _message(address, "user", "who has this", "2027-01-06T08:00:00", False)
    res = _patch(address, assignee_email=_ASSIGNEE_A)
    assert res.status_code == 200, res.text
    assert _thread_record(address)["assignee_email"] == _ASSIGNEE_A


def test_a_suspended_admin_cannot_be_assigned():
    """An assignment to someone who cannot sign in is a conversation nobody
    owns, and it looks owned."""
    suspended = "zsupp_suspended_admin@test.com"
    _user(suspended, "Zsupp Suspended", role="Admin", status="Suspended")
    address = "zsupp_assign_suspended@test.com"
    _message(address, "user", "who has this", "2027-01-06T08:00:00", False)
    res = _patch(address, assignee_email=suspended)
    assert res.status_code == 400, res.text
    assert _thread_record(address) is None, \
        "a refused assignment still created a row"


def test_a_non_admin_cannot_be_assigned():
    address = "zsupp_assign_traveller@test.com"
    _message(address, "user", "who has this", "2027-01-06T08:00:00", False)
    res = _patch(address, assignee_email=_ALPHA)
    assert res.status_code == 400, res.text
    assert _thread_record(address) is None


def test_an_explicit_null_unassigns():
    """The picker's "nobody" has no sensible string, so null is how it is
    sent -- and null has to be told apart from the field being left out, which
    means leave the assignee alone."""
    address = "zsupp_unassign@test.com"
    _message(address, "user", "hand me back", "2027-01-06T08:00:00", False)
    assert _patch(address, assignee_email=_ASSIGNEE_B).status_code == 200
    assert _thread_record(address)["assignee_email"] == _ASSIGNEE_B

    # Status only: the assignee is not in the body, so it must survive.
    assert _patch(address, status="Resolved").status_code == 200
    assert _thread_record(address)["assignee_email"] == _ASSIGNEE_B

    res = _patch(address, assignee_email=None)
    assert res.status_code == 200, res.text
    assert _thread_record(address)["assignee_email"] is None
    assert res.json()["thread"]["assignee_email"] is None
    assert _thread_record(address)["status"] == "Resolved", \
        "unassigning changed the status"


def test_the_thread_row_is_created_on_first_write():
    """Rows are lazy: most conversations have none, so the first resolve or
    assign is what brings one into existence."""
    address = "zsupp_firstwrite@test.com"
    _message(address, "user", "nobody has touched me", "2027-01-06T08:00:00",
             False)
    assert _thread_record(address) is None
    assert _patch(address, status="Resolved").status_code == 200
    assert _thread_record(address) is not None


def test_a_status_filter_outside_the_vocabulary_is_rejected():
    """An impossible status must not answer like an empty match.

    `status=Resolve` cannot match anything, so without this it returns 200
    with `total: 0` -- in the same payload whose `counts` say 39 are Open.
    A caller cannot tell the typo from a filter that genuinely matched
    nothing. The sibling feedback endpoint was changed to 400 for exactly
    this reason; the two answer an impossible filter the same way.
    """
    _cohort()
    get = lambda s: client.get("/api/admin/support",  # noqa: E731
                               params={"status": s, "page_size": 100},
                               headers=_headers())
    res = get("Resolve")
    assert res.status_code == 400, res.text
    assert "status" in res.json()["detail"].lower()
    # The real ones still work, and "" is still All rather than a search for
    # a blank status.
    assert get("Open").status_code == 200
    assert get("").json()["total"] == _list()["total"]


def test_patching_an_address_that_was_never_in_support_is_a_404():
    """The same rule the detail GET uses: no messages and no row is not a
    conversation. Without this, a typo in the address writes a stranger's
    email into `support_threads` -- a personal-data row for someone who
    never contacted support, created by a URL nobody checked.

    It is deliberately the GET's condition and not "has messages", so a
    thread whose messages were purged can still be resolved from the list
    that is still showing it.
    """
    address = "zsupp_never_wrote_in@test.com"
    res = _patch(address, status="Resolved")
    assert res.status_code == 404, res.text
    assert _thread_record(address) is None, "a rejected patch left a row"


def test_updated_at_moves_on_every_write():
    address = "zsupp_updatedat@test.com"
    _message(address, "user", "tick", "2027-01-06T08:00:00", False)
    assert _patch(address, status="Resolved").status_code == 200
    first = _thread_record(address)["updated_at"]
    assert first
    assert _patch(address, status="Open").status_code == 200
    assert _thread_record(address)["updated_at"] >= first


def test_the_change_is_audited():
    address = "zsupp_audited@test.com"
    _message(address, "user", "on the record", "2027-01-06T08:00:00", False)
    assert _patch(address, status="Resolved").status_code == 200
    entries = _audits("support_thread_update")
    assert (_ADMIN_EMAIL, address, "Resolved") in entries, entries


def test_patch_returns_the_thread_in_the_detail_endpoints_shape():
    """One type for both, so the page can drop the PATCH response straight
    into the state the GET filled."""
    address = "zsupp_sameshape@test.com"
    _message(address, "user", "shape me", "2027-01-06T08:00:00", False)
    patched = _patch(address, status="Resolved", assignee_email=_ASSIGNEE_A)
    assert patched.status_code == 200, patched.text
    fetched = client.get(f"/api/admin/support/{address}", headers=_headers())
    assert fetched.status_code == 200, fetched.text
    assert patched.json()["thread"] == fetched.json()["thread"]


def test_patch_needs_an_admin_token():
    assert client.patch(f"/api/admin/support/{_ALPHA}",
                        json={"status": "Resolved"}).status_code in (401, 403)


# ── The purge sweep ─────────────────────────────────────────────────────────

def test_purge_deletes_the_thread_record_with_the_conversation():
    """`support_threads` is keyed on the TRAVELLER's address, so the sweep
    that answers a deletion request has to take it too -- the row beside
    `support_messages`, which that sweep already deletes.

    Deleted rather than anonymised, unlike the reports and the feedback the
    same sweep keeps: there is no substance to preserve, only a status, an
    assignee and two timestamps describing messages that are themselves
    going; and `user_email` is the primary key, so anonymising would collide
    on the second purged traveller.

    The row is created through the PATCH endpoint on purpose -- that, and
    replying, are the only two things that ever create one, so this is the
    path a real purged address would have taken.
    """
    address = "zsupp_purged@test.com"
    _message(address, "user", "Where is my wallet?", "2027-01-07T08:00:00",
             False)
    assert _patch(address, status="Resolved",
                  assignee_email=_ASSIGNEE_A).status_code == 200
    assert _thread_record(address) is not None, "fixture never wrote a row"

    db = main.SessionLocal()
    try:
        counts = main.purge_personal_data(db, address, main._account_id(db, address))
        db.commit()
    finally:
        db.close()

    assert counts.get("support_threads") == 1, (
        f"the sweep did not report deleting the thread record: {counts}")
    assert _thread_record(address) is None
    db = main.SessionLocal()
    try:
        assert db.query(main.SupportThread).filter(
            main.SupportThread.user_email == address).count() == 0
        # Not just the key: nothing anywhere in the table still names them.
        survivors = [r.user_email for r in db.query(main.SupportThread).all()]
        assert address not in survivors
    finally:
        db.close()


# ── Reply touches the thread ────────────────────────────────────────────────

def test_a_reply_creates_the_thread_row_when_there_is_none():
    address = "zsupp_replycreates@test.com"
    _cohort()
    _message(address, "user", "a question", "2027-01-07T08:00:00", False)
    assert _thread_record(address) is None
    res = client.post("/api/admin/support/reply",
                      json={"email": address, "text": "an answer"},
                      headers=_headers())
    assert res.status_code == 200, res.text
    row = _thread_record(address)
    assert row is not None, "replying left the conversation with no record"
    assert row["updated_at"], "the thread was created without a timestamp"


def test_a_reply_does_not_resolve_an_open_thread():
    """Answering someone is not closing them out. Auto-resolving here would
    silently shut threads an admin meant to keep open -- and the admin would
    find out by the conversation vanishing from the Open segment."""
    address = "zsupp_replyopen@test.com"
    _cohort()
    _message(address, "user", "still an issue", "2027-01-07T08:00:00", False)
    assert _patch(address, assignee_email=_ASSIGNEE_B).status_code == 200
    assert _thread_record(address)["status"] == "Open"

    res = client.post("/api/admin/support/reply",
                      json={"email": address, "text": "here is a workaround"},
                      headers=_headers())
    assert res.status_code == 200, res.text
    row = _thread_record(address)
    assert row["status"] == "Open", "a reply resolved the thread"
    assert row["resolved_at"] is None
    assert row["assignee_email"] == _ASSIGNEE_B, \
        "a reply dropped the assignee"


def test_a_reply_does_not_reopen_a_resolved_thread():
    """The other direction of the same rule: replying to a finished
    conversation -- "glad it worked out" -- must not put it back in the
    queue."""
    address = "zsupp_replyresolved@test.com"
    _cohort()
    _message(address, "user", "thanks", "2027-01-07T08:00:00", False)
    assert _patch(address, status="Resolved").status_code == 200
    stamp = _thread_record(address)["resolved_at"]
    assert stamp

    res = client.post("/api/admin/support/reply",
                      json={"email": address, "text": "glad it worked out"},
                      headers=_headers())
    assert res.status_code == 200, res.text
    row = _thread_record(address)
    assert row["status"] == "Resolved"
    assert row["resolved_at"] == stamp, \
        "a reply rewrote the resolution stamp"


def test_a_reply_moves_updated_at():
    address = "zsupp_replytouch@test.com"
    _cohort()
    _message(address, "user", "a question", "2027-01-07T08:00:00", False)
    assert _patch(address, status="Open").status_code == 200
    before = _thread_record(address)["updated_at"]
    res = client.post("/api/admin/support/reply",
                      json={"email": address, "text": "an answer"},
                      headers=_headers())
    assert res.status_code == 200, res.text
    assert _thread_record(address)["updated_at"] > before
