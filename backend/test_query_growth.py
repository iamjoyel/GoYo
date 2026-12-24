"""Phase 2 of the performance work: lists and statistics that stay fast as the data
grows. Each test uses a database of its own, on SQLite and, in CI, on Postgres too,
because the statistics are counted by the database and the two differ over GROUP BY.

What these hold:
  * Connect's lists, chats and search, and a traveller's progress, send the same
    number of queries however many people or visits there are;
  * the signed-in places list is the shared one plus the caller's own submissions,
    and never goes backwards after a change;
  * the 100 m spacing rule still holds, the date line included, without reading
    every place;
  * the analytics numbers are the ones the old row-by-row count gave.

Same DB hazard as test_place_hours_api.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import itertools
import os
import sys
import uuid
from datetime import datetime, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_query_growth.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi import HTTPException, Response  # noqa: E402
from sqlalchemy import create_engine, event, text  # noqa: E402
from sqlalchemy.orm import sessionmaker  # noqa: E402
from sqlalchemy.pool import StaticPool  # noqa: E402

_PG = os.getenv("GOYO_TEST_POSTGRES_URL")
_seq = itertools.count(1)
ME = "me@growth.test"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(params=["sqlite", pytest.param("postgres", marks=pytest.mark.skipif(
    not _PG, reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL"))])
def S(request, monkeypatch):
    """A session factory on an empty database nothing else uses."""
    schema = f"growth_{uuid.uuid4().hex[:8]}"
    if request.param == "sqlite":
        engine = create_engine("sqlite://", poolclass=StaticPool,
                               connect_args={"check_same_thread": False})
    else:
        admin = create_engine(_PG)
        with admin.begin() as conn:
            conn.execute(text(f"CREATE SCHEMA {schema}"))
        engine = create_engine(_PG, connect_args={"options": f"-csearch_path={schema}"})
    main.Base.metadata.create_all(engine)
    monkeypatch.setattr(main, "require_self", lambda request, email: email)
    main._invalidate_places_cache()
    yield sessionmaker(bind=engine, autoflush=False)
    main._invalidate_places_cache()
    engine.dispose()
    if request.param == "postgres":
        with admin.begin() as conn:
            # A session a test left open would hold this up for ever: fail instead.
            conn.execute(text("SET LOCAL lock_timeout = '10s'"))
            conn.execute(text(f"DROP SCHEMA {schema} CASCADE"))
        admin.dispose()


def _queries(S, call):
    """How many statements `call(db)` sends, and what it returns."""
    sent = []

    def note(conn, cursor, statement, *rest):
        sent.append(statement)

    with S() as db:
        event.listen(db.get_bind(), "before_cursor_execute", note)
        try:
            result = call(db)
        finally:
            event.remove(db.get_bind(), "before_cursor_execute", note)
    return len(sent), result


def _traveller(db, email, **card):
    db.add(main.User(user_name=email.split("@")[0], email=email, role="User",
                     status="Active", dob="1990-01-01"))
    # No user_id: a card the app makes has none, only the address.
    db.add(main.ConnectProfile(**{**dict(
        user_email=email, display_name="Traveller", age=30, gender="other",
        discoverable=True, shadowbanned=False, trust_score=100.0,
        home_lat=55.9, home_lon=-3.2), **card}))


def _people(S, count):
    """`count` more travellers who like ME, each with a chat of two messages."""
    with S() as db:
        if not db.query(main.User).filter(main.User.email == ME).first():
            _traveller(db, ME)
        for _ in range(count):
            n = next(_seq)
            email = f"t{n}@growth.test"
            _traveller(db, email)
            db.add(main.SwipeAction(swiper_email=email, target_email=ME, action="like",
                                    created_at="2026-12-01 10:00:00"))
            match = main.ConnectMatch(user_a=ME, user_b=email, created_at="2026-12-01")
            db.add(match)
            db.flush()
            for t in ("hello", "again"):
                db.add(main.ConnectMessage(match_id=match.id, sender_email=email, text=t,
                                           created_at="2026-12-01 10:00:00", read=False))
        db.commit()


@pytest.mark.parametrize("read", [
    lambda db: main.connect_discover(ME, db=db)["profiles"],
    lambda db: main.connect_nearby(ME, 55.9, -3.2, db=db)["profiles"],
    lambda db: main.connect_search(ME, "trav", None, db=db)["profiles"],
    lambda db: main.connect_likes(ME, None, db=db)["profiles"],
    lambda db: main.connect_matches(ME, db=db)["matches"],
], ids=["discover", "nearby", "search", "likes", "matches"])
def test_more_people_cost_no_more_queries(S, read):
    _people(S, 3)
    _queries(S, read)            # every card gets its handle the first time it is seen
    before, few = _queries(S, read)
    _people(S, 12)
    first, _ = _queries(S, read)               # twelve cards with no handle yet
    after, many = _queries(S, read)

    assert (len(few), len(many)) == (3, 15)
    assert after == before
    assert first <= before + 20                # one write each, and no re-reading
    with S() as db:
        assert db.query(main.ConnectProfile).filter(
            main.ConnectProfile.user_email != ME,
            main.ConnectProfile.public_id.is_(None)).count() == 0


def _groups(S, count):
    """`count` more groups ME is in, as many invitations and as many groups ME left,
    each from somebody new who said two things in it."""
    with S() as db:
        if not db.query(main.User).filter(main.User.email == ME).first():
            _traveller(db, ME)
        db.flush()
        me = db.query(main.User.id).filter(main.User.email == ME).scalar()
        for status in ("active", "invited", "left") * count:
            n = next(_seq)
            _traveller(db, f"g{n}@growth.test")
            db.flush()
            other = db.query(main.User.id).filter(
                main.User.email == f"g{n}@growth.test").scalar()
            group = main.ConnectGroup(ref=f"g{n}", name="Skye", created_by_id=other)
            db.add(group)
            db.flush()
            for uid, standing in ((other, "active"), (me, status)):
                db.add(main.ConnectGroupMember(
                    group_id=group.id, user_id=uid, role="member", status=standing,
                    invited_by_id=other, first_message_id=1))
            for t in ("hello", "again"):
                said = main.ConnectGroupMessage(group_id=group.id, sender_id=other,
                                                kind="text", text=t)
                db.add(said)
            if status == "left":
                db.flush()
                db.query(main.ConnectGroupMember).filter_by(
                    group_id=group.id, user_id=me).update(
                        {"last_message_id": said.id, "left_name": "Skye"})
        db.commit()
        return me


def test_more_groups_cost_no_more_queries(S, monkeypatch):
    me = _groups(S, 1)
    monkeypatch.setattr(main, "_group_caller", lambda request, db: (ME, me))
    read = lambda db: main.connect_groups(None, db=db)  # noqa: E731
    _queries(S, read)            # every card gets its handle the first time it is seen
    before, few = _queries(S, read)
    _groups(S, 19)
    first, _ = _queries(S, read)               # 57 cards with no handle yet
    after, many = _queries(S, read)

    for out, count in ((few, 1), (many, 20)):
        assert [g["unread"] for g in out["groups"]] == [2] * count
        assert all(g["last_message"]["sender_name"] for g in out["groups"])
        assert len([i for i in out["invitations"] if i["invited_by"]]) == count
        assert len([k for k in out["kept"] if k["last_message"]["sender_name"]]) == count
    assert after == before
    assert first <= before + 65                # one write each, and no re-reading


def test_more_messages_on_a_page_cost_no_more_queries(S, monkeypatch):
    """Each from somebody else, liked, and quoting a message on no page."""
    me = _groups(S, 1)
    monkeypatch.setattr(main, "_group_caller", lambda request, db: (ME, me))
    with S() as db:
        group = db.query(main.ConnectGroup).order_by(main.ConnectGroup.id).first()
        quoted = [main.ConnectGroupMessage(group_id=group.id, kind="text", text="early")
                  for _ in range(100)]
        db.add_all(quoted)
        db.flush()
        for early in quoted:
            n = next(_seq)
            _traveller(db, f"m{n}@growth.test")
            db.flush()
            sender = db.query(main.User.id).filter(
                main.User.email == f"m{n}@growth.test").scalar()
            said = main.ConnectGroupMessage(group_id=group.id, sender_id=sender,
                                            kind="text", text="hello",
                                            reply_to_id=early.id)
            db.add(said)
            db.flush()
            db.add(main.ConnectGroupMessageLike(message_id=said.id, user_id=sender))
        db.commit()
        ref = group.ref

    def read(limit):
        return lambda db: main.connect_group_messages(ref, None, limit=limit, db=db)

    _queries(S, read(100))       # every card gets its handle the first time it is seen
    few, ten = _queries(S, read(10))
    many, hundred = _queries(S, read(100))

    for page, count in ((ten, 10), (hundred, 100)):
        assert len(page["replies"]) == count and page["has_more"] is True
        assert len({m["sender"]["public_id"] for m in page["messages"]}) == count
        assert all(m["likes"] == 1 for m in page["messages"])
    assert many == few


def test_a_chat_shows_its_newest_message_and_its_own_unread_count(S):
    _people(S, 2)
    with S() as db:
        match = db.query(main.ConnectMatch).order_by(main.ConnectMatch.id).first()
        db.add(main.ConnectMessage(match_id=match.id, sender_email=ME, text="mine",
                                   created_at="2026-12-02 10:00:00", read=False))
        db.commit()
        first = match.id
    _, out = _queries(S, lambda db: main.connect_matches(ME, db=db)["matches"])

    by_id = {m["match_id"]: m for m in out}
    assert [m["match_id"] for m in out] == sorted(by_id, reverse=True)
    assert by_id[first]["last_message"]["text"] == "mine"
    assert by_id[first]["last_message"]["mine"] is True
    assert {m["unread"] for m in out} == {2}
    assert all(m["other"]["id"] and "email" not in m["other"] for m in out)


def test_progress_reads_the_visits_once(S):
    """While coins are owed, settling them commits, and every visit used to be read
    again afterwards, one query each."""
    with S() as db:
        user = main.User(user_name="me", email=ME, role="User", status="Active")
        db.add(user)
        db.commit()
        uid = user.id

    def visits(count):
        with S() as db:
            for _ in range(count):
                n = next(_seq)
                place = main.Place(latitude=n * 0.01, longitude=5.0, place_name=f"P{n}",
                                   status="approved")
                db.add(place)
                db.flush()
                db.add(main.PlaceVisit(user_id=uid, owner_state="owned", user_email=ME,
                                       place_id=place.id, points_awarded=500,
                                       visited_at="2026-12-01T10:00:00"))
            db.commit()

    read = lambda db: main.user_progress(db, ME, uid)  # noqa: E731
    visits(3)
    _queries(S, read)
    before, few = _queries(S, read)
    visits(20)
    after, many = _queries(S, read)

    assert (len(few["completed_place_ids"]), many["completed_count"]) == (3, 23)
    assert after <= before + 3


def _place(S, lat, lon=0.0, **kw):
    with S() as db:
        p = main.Place(**{**dict(latitude=lat, longitude=lon, place_name=f"P{next(_seq)}",
                                 status="approved"), **kw})
        db.add(p)
        db.commit()
        return p.id


class _Request:
    def __init__(self, etag=None):
        self.headers = {"if-none-match": etag} if etag else {}


def _mine(S, etag=None, email=ME):
    response = Response()
    sent, body = _queries(S, lambda db: main.get_app_places(
        _Request(etag), response, email=email, limit=None, offset=0, db=db))
    return sent, body, response.headers.get("etag")


def test_the_signed_in_list_is_the_shared_one_plus_my_own(S):
    a = _place(S, 1)
    b = _place(S, 2, status="pending", created_by=ME)
    _place(S, 3, status="pending", created_by="other@growth.test")
    _, body, etag = _mine(S)
    assert [p["id"] for p in body] == [a, b]

    sent, again, same = _mine(S)
    assert again == body and same == etag
    assert sent <= 3, "an unchanged list is not rebuilt for each person"
    assert _mine(S, etag)[1].status_code == 304
    # Somebody else's answer is never confused with mine.
    assert [p["id"] for p in _mine(S, etag, "new@growth.test")[1]] == [a]


def test_my_spot_stays_when_another_worker_approves_it(S):
    """The approving worker drops its own cached list, not this one's."""
    mine = _place(S, 2, status="pending", created_by=ME)
    _mine(S)
    with S() as db:
        db.query(main.Place).update({"status": "approved"})
        db.commit()

    assert [p["id"] for p in _mine(S)[1]] == [mine]


def test_a_refill_never_puts_an_old_list_back(S, monkeypatch):
    """A place changes while the list is being rebuilt."""
    _place(S, 1)
    real, fired = main.PlaceSchema.from_orm, []

    def slow(p):
        if not fired:
            fired.append(1)
            main._invalidate_places_cache()
        return real(p)

    monkeypatch.setattr(main.PlaceSchema, "from_orm", slow)
    _mine(S)

    assert main._PLACES_CACHE["list"] is None


@pytest.mark.parametrize("lon, other_lon, clash", [
    (0.0, 0.0008, True), (0.0, 0.0012, False), (179.9998, -179.9998, True)])
def test_spacing_rule_reads_only_nearby_places(S, monkeypatch, lon, other_lon, clash):
    for k in range(30):
        _place(S, 10 + k)
    _place(S, 0.0, other_lon)
    compared = []
    real = main.calculate_haversine_km
    monkeypatch.setattr(main, "calculate_haversine_km",
                        lambda *a: compared.append(a) or real(*a))
    new = main.PlaceCreateSchema(place_name="New spot", latitude=0.0, longitude=lon,
                                 created_by=ME, category_ids=[])
    detail = ""
    with S() as db:
        try:
            main.save_app_place(new, _Request(), db)
        except HTTPException as e:
            detail = str(e.detail)

    assert ("m away" in detail) is clash
    assert len(compared) == 1


def test_analytics_counts(S):
    now = datetime.now()
    ago = lambda d: (now - timedelta(days=d)).isoformat()  # noqa: E731
    with S() as db:
        db.add_all([main.User(user_name=f"u{i}", email=f"u{i}@growth.test", role=r,
                              status="Active") for i, r in enumerate(("User", "User", "Admin"))])
        for email, days, device in (("a", 0, "Pixel"), ("a", 0, "Pixel"), ("b", 0, "iPhone"),
                                    ("a", 2, None), ("a", 40, "Pixel")):
            db.add(main.LoginEvent(user_email=email, created_at=ago(days), device_name=device))
        for name, ms, status in (("/a", 100, 200), ("/a", 300, 500), ("/a", None, 200),
                                 ("/b", 900, None), ("/b", 0, 200)):
            db.add(main.TelemetryEvent(install_id="i", kind="api", name=name, duration_ms=ms,
                                       status_code=status, debug=False, created_at=ago(1),
                                       app_version="1.0.4" if name == "/a" else ""))
        db.commit()
    _, out = _queries(S, lambda db: main.get_analytics(db=db))

    assert out["kpis"]["sessions_today"] == 3 and out["kpis"]["dau_today"] == 2
    assert [d["count"] for d in out["sessions_by_day"]][-3:] == [1, 0, 3]
    assert sum(d["count"] for d in out["sessions_by_day"]) == 4
    assert out["users_by_role"] == [{"label": "User", "value": 2}, {"label": "Admin", "value": 1}]
    assert out["devices"] == [{"label": "Pixel", "value": 3}, {"label": "—", "value": 1},
                              {"label": "iPhone", "value": 1}]
    client = out["client"]
    assert client["avg_api_ms"] == 433                     # (100 + 300 + 900) / 3
    assert client["api_error_rate"] == 40.0                # the 500, and the one with no answer
    assert client["slowest_calls"] == [{"name": "/b", "avg_ms": 900}, {"name": "/a", "avg_ms": 200}]
    assert client["versions"] == [{"label": "1.0.4", "value": 3}]
    _queries(S, lambda db: main.get_stats(db=db))


def test_admin_users_come_a_page_at_a_time(S):
    with S() as db:
        for i in range(1, 8):
            db.add(main.User(user_name=f"Ann_{i}" if i < 6 else f"bob{i}",
                             email=f"u{i}@growth.test", role="User",
                             status="Suspended" if i == 1 else "Active"))
        db.commit()
    with S() as db:
        page = main.get_users(page=2, page_size=3, q="", status="", db=db)
        assert [u.email[:2] for u in page["users"]] == ["u4", "u5", "u6"]
        assert page["total"] == 7
        # Search covers every account, name or address, and reads _ as itself.
        found = main.get_users(page=1, page_size=3, q=" ann_ ", status="Active", db=db)
        assert (found["total"], len(found["users"])) == (4, 3)
        assert main.get_users(page=1, page_size=3, q="U7@", status="", db=db)["total"] == 1
        assert main.get_users(page=1, page_size=3, q="b_b", status="", db=db)["total"] == 0
        # A dashboard loaded before pages existed still gets every account.
        assert len(main.get_users(page=0, page_size=3, q="", status="", db=db)) == 7


def test_admin_coins_come_a_page_at_a_time_with_whole_totals(S):
    with S() as db:
        for i in range(1, 6):
            user = main.User(user_name=f"t{i}", email=f"c{i}@growth.test",
                             role="User", status="Active")
            db.add(user)
            db.flush()
            row = main.UserCoin(user_email=user.email, user_id=user.id, owner_state="owned",
                                coins=i * 10, paid_levels=1, awaiting_coins=False)
            main._seal_coin_row(row)
            if i == 1:
                row.coins = 11   # edited behind the seal's back
            db.add(row)
        db.commit()
    with S() as db:
        page = main.admin_list_coins(page=2, page_size=2, q="", db=db)
        assert [(r["rank"], r["coins"]) for r in page["coins"]] == [(3, 30), (4, 20)]
        assert (page["total"], page["in_wallets"], page["tampered"]) == (5, 151, 1)
        # A search keeps each traveller's rank, and the totals stay whole.
        found = main.admin_list_coins(page=1, page_size=2, q="C4@", db=db)
        assert [r["rank"] for r in found["coins"]] == [2]
        assert (found["total"], found["in_wallets"]) == (1, 151)
        assert len(main.admin_list_coins(page=0, page_size=2, q="", db=db)["coins"]) == 5
