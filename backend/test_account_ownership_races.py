"""Account-ID ownership under real concurrency (Postgres only).

A rename moves an account's address-keyed rows in one transaction, but a write
that read the old address a moment earlier can still land after the sweep. The
address lock (_lock_address, shared for writers through _guard_address_writes,
exclusive for renames and new accounts) and address_events decide every such
race: the write either commits before the rename and is moved with the rest,
or it is refused. Advisory locks are a no-op on SQLite, so these run only when
GOYO_TEST_POSTGRES_URL points at a throwaway database (CI's postgres:16).
"""
import os
import threading
import time
import uuid

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_account_ownership_races.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest
from fastapi import HTTPException
from sqlalchemy import create_engine, event, text
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import sessionmaker

import key_service
import main

pg_only = pytest.mark.skipif(
    not os.getenv("GOYO_TEST_POSTGRES_URL"),
    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")


def _addr(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@races.test"


@pytest.fixture(autouse=True)
def _idle_maintenance(monkeypatch):
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda *a, **k: {})


@pytest.fixture(scope="module")
def pg_sessions():
    engine = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"],
                           pool_size=20, max_overflow=10)
    main.Base.metadata.create_all(engine)
    with engine.connect() as conn:
        main._run_additive_migrations(conn, False)   # the one-owner indexes
    factory = sessionmaker(bind=engine, autoflush=False)
    # The same two listeners production's SessionLocal carries.
    event.listen(factory, "after_begin", main._session_opened)
    event.listen(factory, "before_flush", main._guard_address_writes)
    yield factory
    engine.dispose()


@pytest.fixture
def S(pg_sessions):
    with pg_sessions() as db:
        db.execute(text(
            "TRUNCATE global_vault, user_coins, referrals, deleted_accounts, "
            "address_events, ownership_reviews, connect_matches, "
            "connect_notifications, connect_master_keys, users "
            "RESTART IDENTITY CASCADE"))
        db.commit()
    return pg_sessions


def _user(S, email, role="User"):
    with S() as db:
        u = main.User(user_name=email.split("@")[0], email=email, password="x",
                      role=role, status="Active", joined="Nov 01, 2026")
        db.add(u)
        db.commit()
        return u.id


def _rename(db, user_id, old, new):
    """What #92's confirm does around _move_account_email."""
    user = db.query(main.User).filter(main.User.id == user_id).one()
    main._move_account_email(db, user, old, new)
    user = db.query(main.User).filter(main.User.id == user_id).with_for_update().one()
    user.email = new
    db.commit()


def _match(S, a, b):
    lo, hi = sorted([a, b])
    with S() as db:
        m = main.ConnectMatch(user_a=lo, user_b=hi, created_at="2026-11-21 10:00:00")
        db.add(m)
        db.commit()
        return m.id


def _notification(address):
    return main.ConnectNotification(user_email=address, type="message",
                                    payload="{}", created_at="2026-11-21 10:00:00")


@pg_only
def test_a_write_that_read_the_old_address_before_the_rename_is_refused(S):
    old, new, friend = _addr("old"), _addr("new"), _addr("friend")
    uid = _user(S, old, "Admin")
    _user(S, friend)
    mid = _match(S, old, friend)

    writer = S()
    try:
        m = writer.query(main.ConnectMatch).filter(main.ConnectMatch.id == mid).one()
        target = m.user_a if m.user_a == old else m.user_b     # read: the old address
        with S() as renamer:
            _rename(renamer, uid, old, new)
        writer.add(_notification(target))
        with pytest.raises(HTTPException) as err:
            writer.commit()
        assert err.value.status_code == 409
        writer.rollback()
    finally:
        writer.close()
    with S() as db:
        assert db.query(main.ConnectNotification).filter(
            main.ConnectNotification.user_email == old).count() == 0


@pg_only
def test_a_write_that_flushed_first_holds_the_rename_and_is_moved_with_it(S):
    old, new = _addr("old"), _addr("new")
    uid = _user(S, old, "Admin")
    writer = S()
    writer.add(_notification(old))
    writer.flush()                      # holds the address lock, shared
    done, errors = threading.Event(), []

    def rename():
        try:
            with S() as db:
                _rename(db, uid, old, new)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            done.set()

    t = threading.Thread(target=rename)
    t.start()
    assert not done.wait(1.5), "the rename did not wait for the in-flight write"
    writer.commit()
    writer.close()
    t.join(timeout=60)
    assert done.is_set() and not errors, errors
    with S() as db:
        rows = db.query(main.ConnectNotification).all()
        assert [r.user_email for r in rows] == [new]


@pg_only
def test_two_new_accounts_for_one_address_make_one(S):
    address = _addr("signup")
    gate, outcomes = threading.Barrier(4), []

    def signup():
        db = S()
        try:
            gate.wait()
            main._create_oauth_user(db, address, "Ann", "B", "1990-01-01", "female")
            outcomes.append("ok")
        except HTTPException as exc:
            outcomes.append(exc.status_code)
        except IntegrityError:
            outcomes.append("unique")
        finally:
            db.close()

    threads = [threading.Thread(target=signup) for _ in range(4)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=60)
    assert outcomes.count("ok") == 1, outcomes
    assert set(outcomes) <= {"ok", 409}, outcomes     # refused, never a 500
    with S() as db:
        assert db.query(main.User).filter(main.User.email == address).count() == 1


@pg_only
def test_racing_first_wallets_for_one_account_make_one(S):
    address = _addr("wallet")
    uid = _user(S, address)
    gate, errors = threading.Barrier(6), []

    def first_visit():
        db = S()
        try:
            gate.wait()
            main._get_coin_row(db, address)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            db.close()

    threads = [threading.Thread(target=first_visit) for _ in range(6)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=60)
    assert not errors, errors
    with S() as db:
        assert db.query(main.UserCoin).filter(main.UserCoin.user_id == uid).count() == 1


@pg_only
def test_the_reseal_racing_payouts_keeps_every_coin_and_every_seal(S, monkeypatch):
    monkeypatch.setattr(main, "WALLET_SEAL_V2", False)
    emails = [_addr(f"payee{i}") for i in range(4)]
    with S() as db:
        for _ in range(4):
            main._mint_signup_coins(db)             # 400 coins in the vault
    for e in emails:
        _user(S, e)
        with S() as db:
            main._get_coin_row(db, e)               # v1 wallets
    monkeypatch.setattr(main, "WALLET_SEAL_V2", True)
    gate, errors = threading.Barrier(len(emails) + 1), []

    def pay(email):
        db = S()
        try:
            gate.wait()
            for _ in range(3):
                main._credit_wallet_from_vault(db, email, 5)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            db.close()

    def reseal():
        db = S()
        try:
            gate.wait()
            main.reseal_wallets(db)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            db.close()

    threads = [threading.Thread(target=pay, args=(e,)) for e in emails]
    threads.append(threading.Thread(target=reseal))
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=120)
    assert not errors, errors
    with S() as db:
        v = db.query(main.GlobalVault).one()
        wallets = db.query(main.UserCoin).all()
        assert all(main._coin_row_verified(w) for w in wallets)
        assert sum(w.coins or 0 for w in wallets) == 60
        assert (v.total_minted or 0) == (v.coins or 0) + 60
