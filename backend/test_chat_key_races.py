"""A Connect conversation must end up with exactly one chat key.

POST /api/connect/chat/{id}/key creates the key on first request and stores it
wrapped once per participant. The uniqueness rule is per (match, participant),
so when both people opened a new chat at the same moment, each request found no
key on either side, each minted its own, and both inserts succeeded: from then
on each side sealed messages with a key the other did not hold, and nothing
ever said so.

The hermetic tests force that interleaving on SQLite. The real-concurrency test
needs a Postgres (the per-match advisory lock is a no-op on SQLite) and runs
only when GOYO_TEST_POSTGRES_URL points at a throwaway database, as in CI.
"""
import os
import threading
import uuid

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_chat_key_races.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest
from sqlalchemy import create_engine, text
from sqlalchemy.orm import sessionmaker

import main


class _AuthedRequest:
    """A Request stand-in carrying a genuine session token for `email`."""

    def __init__(self, email):
        self.headers = {
            "authorization": f"Bearer {main.create_session_token(email)}"}
        self.client = None
        self.url = None


def _email(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@keys.test"


def _users(*emails):
    # Session tokens are checked against the users table in main's own DB.
    with main.SessionLocal() as db:
        for e in emails:
            db.add(main.User(user_name=e.split("@")[0], email=e,
                             password="x", role="User", status="Active",
                             joined="2026-01-01"))
        db.commit()


def _pair(db, masters=True):
    a, b = _email("a"), _email("b")
    _users(a, b)
    match = main.ConnectMatch(user_a=a, user_b=b, created_at=main._now_str())
    db.add(match)
    db.commit()
    if masters:
        # Both have signed in before, as any matched traveller has.
        main._master_key_for(db, a)
        main._master_key_for(db, b)
    return a, b, match.id


def _chat_key(db, match_id, who):
    return main.connect_chat_key(
        match_id, main.MasterKeySchema(email=who),
        _AuthedRequest(who), db)["chat_key"]


def _stored_keys(db, match_id):
    """Every participant's stored copy, opened: {email: key bytes}."""
    out = {}
    for row in db.query(main.ChatKey).filter(
            main.ChatKey.match_id == match_id).all():
        master = main._master_key_for(db, row.user_email)
        out[row.user_email] = main.key_service.unwrap_chat_key(
            row.user_email, match_id, master, row.wrapped_key)
    return out


# ── Hermetic (SQLite) ────────────────────────────────────────────────────────

def test_the_first_request_stores_the_same_key_for_both_participants():
    """One key per conversation, wrapped for each side at the moment it is
    made, so the other side's first request has nothing left to decide."""
    with main.SessionLocal() as db:
        a, b, match_id = _pair(db)
        key = _chat_key(db, match_id, a)
        stored = _stored_keys(db, match_id)
        assert set(stored) == {a, b}
        assert stored[a] == stored[b] == main.key_service.unb64(key)
        assert _chat_key(db, match_id, b) == key


def test_the_other_side_minting_mid_request_still_leaves_one_key(monkeypatch):
    """The production interleaving: A finds no key on either side, and before
    A writes, B's request runs start to finish. A must come back with B's key,
    not a second one of its own."""
    with main.SessionLocal() as db:
        a, b, match_id = _pair(db)

    real_new_key = main.key_service.new_key
    calls, b_key = [], []

    def new_key():
        calls.append(1)
        if len(calls) == 1:
            with main.SessionLocal() as other_db:
                b_key.append(_chat_key(other_db, match_id, b))
        return real_new_key()

    monkeypatch.setattr(main.key_service, "new_key", new_key)
    with main.SessionLocal() as db:
        a_key = _chat_key(db, match_id, a)
    monkeypatch.setattr(main.key_service, "new_key", real_new_key)

    assert a_key == b_key[0]
    with main.SessionLocal() as db:
        stored = _stored_keys(db, match_id)
        assert stored[a] == stored[b] == main.key_service.unb64(a_key)
        assert _chat_key(db, match_id, b) == a_key


def test_a_match_stored_in_mixed_case_still_gets_one_row_per_person():
    """Key rows live under lower-case emails. The other side's copy has to be
    written and found that way too, or their own request adds a second row."""
    with main.SessionLocal() as db:
        a, b = _email("a"), _email("Bob")
        _users(a, b)
        match = main.ConnectMatch(user_a=a, user_b=b,
                                  created_at=main._now_str())
        db.add(match)
        db.commit()
        main._master_key_for(db, a)
        main._master_key_for(db, b)
        key = _chat_key(db, match.id, a)
        assert _chat_key(db, match.id, b) == key
        emails = sorted(r.user_email for r in db.query(main.ChatKey).filter(
            main.ChatKey.match_id == match.id).all())
        assert emails == sorted([a, b.lower()])


def test_a_participant_without_a_master_key_is_not_given_one_here():
    """Their master key is made on their own sign-in. Creating it on someone
    else's request would commit mid-way and drop the per-match lock."""
    with main.SessionLocal() as db:
        a, b, match_id = _pair(db, masters=False)
        key = _chat_key(db, match_id, a)
        assert db.query(main.UserMasterKey).filter(
            main.UserMasterKey.user_email == b).count() == 0
        assert set(_stored_keys(db, match_id)) == {a}
        # When they do arrive, they get the conversation's key, not a new one.
        assert _chat_key(db, match_id, b) == key


def test_an_existing_one_sided_key_is_reissued_and_never_rewritten():
    """Conversations keyed before this change hold one row; the other side
    must get that same key, and the stored row must not change."""
    with main.SessionLocal() as db:
        a, b, match_id = _pair(db)
        master_a = main._master_key_for(db, a)
        old = main.key_service.new_key()
        db.add(main.ChatKey(match_id=match_id, user_email=a,
                            wrapped_key=main.key_service.wrap_chat_key(
                                a, match_id, master_a, old),
                            created_at=main._now_str()))
        db.commit()
        before = db.query(main.ChatKey).filter(
            main.ChatKey.match_id == match_id,
            main.ChatKey.user_email == a).one().wrapped_key

        assert _chat_key(db, match_id, b) == main.key_service.b64(old)
        assert _chat_key(db, match_id, a) == main.key_service.b64(old)
        db.expire_all()
        assert db.query(main.ChatKey).filter(
            main.ChatKey.match_id == match_id,
            main.ChatKey.user_email == a).one().wrapped_key == before


# ── Real Postgres: concurrent workers ────────────────────────────────────────

pg_only = pytest.mark.skipif(
    not os.getenv("GOYO_TEST_POSTGRES_URL"),
    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")


@pytest.fixture(scope="module")
def pg_sessions():
    engine = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"],
                           pool_size=20, max_overflow=10)
    main.Base.metadata.create_all(engine)
    yield sessionmaker(bind=engine, autoflush=False)
    engine.dispose()


@pytest.fixture
def S(pg_sessions):
    with pg_sessions() as db:
        db.execute(text(
            "TRUNCATE connect_chat_keys, connect_master_keys, "
            "connect_matches, connect_blocks RESTART IDENTITY CASCADE"))
        db.commit()
    return pg_sessions


@pg_only
def test_both_sides_asking_at_once_get_one_key(S):
    """Both people, on two devices each, open a brand-new chat together.
    Repeated over fresh matches: the unlocked code lost this most rounds."""
    for _ in range(8):
        with S() as db:
            a, b, match_id = _pair(db)
        callers = [a, b, a, b, a, b, a, b]
        gate = threading.Barrier(len(callers))
        keys, errors = [], []

        def run(who):
            db = S()
            # Everything but the request itself happens before the gate, so
            # the requests start as close together as threads allow.
            body = main.MasterKeySchema(email=who)
            req = _AuthedRequest(who)
            main._current_token_version(who)
            try:
                gate.wait()
                keys.append(main.connect_chat_key(
                    match_id, body, req, db)["chat_key"])
            except Exception as exc:  # noqa: BLE001
                errors.append(exc)
            finally:
                db.close()

        threads = [threading.Thread(target=run, args=(w,)) for w in callers]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=120)
        assert not any(t.is_alive() for t in threads), "a request hung"
        assert not errors, errors
        assert len(set(keys)) == 1, "the conversation was given two keys"
        with S() as db:
            stored = _stored_keys(db, match_id)
            assert set(stored) == {a, b}
            assert stored[a] == stored[b] == main.key_service.unb64(keys[0])
