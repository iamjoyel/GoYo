"""The coin ledger must survive two workers touching it at once.

Every coin lives in one sealed `global_vault` row or in a sealed wallet, and
every change used to read those rows, do the arithmetic in Python, re-seal and
write back -- with no lock. Production runs two uvicorn workers on one
Postgres, so two signups could both read coins=1000 and both write 1100: one
mint gone, under a seal that still verifies, because the seal is computed from
whatever was written. The same shape paid a level twice, rewarded a referral
twice and restored a deleted wallet twice.

One invariant catches all of it: coins are only ever created by a mint, and
everything else moves them. So

    total_minted == vault.coins + sum(wallet.coins)

must hold after any interleaving. The production audit on 2026-09-25 found it
intact (1500 == 1480 + 20) but 15 mints for 14 accounts -- the boot backfill
had minted one signup a second time.

The concurrency tests need a real Postgres (FOR UPDATE is a no-op on SQLite)
and run only when GOYO_TEST_POSTGRES_URL points at a throwaway database. The
rest are hermetic.
"""
import os
import threading
import uuid
from datetime import datetime

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_coin_races.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest
from sqlalchemy import create_engine, text
from sqlalchemy.orm import sessionmaker

import main


def _email(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@coins.test"


def _add_user(db, email, status="Active"):
    db.add(main.User(user_name=email.split("@")[0], email=email,
                     password="x", role="User", status=status))
    db.commit()


# ── Hermetic (SQLite) ────────────────────────────────────────────────────────

def test_backfill_never_re_mints_a_signup_after_the_vault_migration():
    """Signup mints without creating a wallet; the backfill used to read "no
    wallet" as "never minted" and mint again on the next boot."""
    db = main.SessionLocal()
    try:
        flag = db.query(main.AppConfig).filter(
            main.AppConfig.key == "coin_model").first()
        assert flag is not None and flag.value == "vault"
        _add_user(db, _email("signup"))       # minted at signup, no wallet yet
        before = main._get_vault(db).total_minted or 0
    finally:
        db.close()

    main.backfill_coin_economy()               # what the next boot runs

    db = main.SessionLocal()
    try:
        assert (main._get_vault(db).total_minted or 0) == before
    finally:
        db.close()


def test_a_referral_is_paid_and_marked_in_one_step_and_never_twice():
    db = main.SessionLocal()
    try:
        main._mint_signup_coins(db)            # make sure the vault can pay
        referrer, referred = _email("referrer"), _email("referred")
        _add_user(db, referrer)        # a wallet belongs to an account
        main._get_coin_row(db, referrer)
        ref = main.Referral(code="GOYO-TEST", referrer_email=referrer,
                            referred_email=referred,
                            created_at=datetime.now().isoformat(),
                            rewarded=False)
        db.add(ref)
        db.commit()

        assert main._credit_wallet_from_vault(
            db, referrer, main.REFERRAL_REWARD, referral=ref)
        db.refresh(ref)
        assert ref.rewarded
        paid = main._get_coin_row(db, referrer).coins

        # Settled already: a second attempt must not pay again.
        assert main._credit_wallet_from_vault(
            db, referrer, main.REFERRAL_REWARD, referral=ref)
        assert main._get_coin_row(db, referrer).coins == paid == \
            main.REFERRAL_REWARD
    finally:
        db.close()


def test_syncing_a_settled_wallet_writes_nothing():
    """/progress calls _sync_coins on every Explore load. Re-sealing a wallet
    that has nothing to settle is a blind write that can land on top of a
    concurrent credit and erase it."""
    db = main.SessionLocal()
    try:
        email = _email("settled")
        _add_user(db, email)           # a wallet belongs to an account
        main._sync_coins(db, email, 0)
        salt = main._get_coin_row(db, email).salt
        main._sync_coins(db, email, 0)
        db.expire_all()
        assert main._get_coin_row(db, email).salt == salt
    finally:
        db.close()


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
            "TRUNCATE global_vault, user_coins, referrals, deleted_accounts, "
            "users RESTART IDENTITY CASCADE"))
        db.commit()
    return pg_sessions


def _seed_vault(S, mints):
    with S() as db:
        for _ in range(mints):
            main._mint_signup_coins(db)


def _race(S, n, work):
    """Run work(session) on n threads released together; re-raise failures."""
    gate, errors = threading.Barrier(n), []

    def run():
        db = S()
        try:
            gate.wait()
            work(db)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            db.close()

    threads = [threading.Thread(target=run) for _ in range(n)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=120)
    assert not any(t.is_alive() for t in threads), "a worker hung on the lock"
    assert not errors, errors


def _ledger(S):
    """Assert the invariant; return (vault coins, total_minted)."""
    with S() as db:
        vaults = db.query(main.GlobalVault).all()
        assert len(vaults) == 1
        v = vaults[0]
        assert main._vault_verified(v), "vault seal broken"
        wallets = db.query(main.UserCoin).all()
        assert all(main._coin_row_verified(w) for w in wallets)
        held = (v.coins or 0) + sum(w.coins or 0 for w in wallets)
        assert (v.total_minted or 0) == held, (
            f"minted {v.total_minted} but vault+wallets hold {held}")
        return v.coins or 0, v.total_minted or 0


@pg_only
def test_concurrent_signup_mints_are_never_lost(S):
    _race(S, 8, lambda db: [main._mint_signup_coins(db) for _ in range(5)])
    assert _ledger(S) == (4000, 4000)


@pg_only
def test_the_first_coin_writes_on_an_empty_database_make_one_vault(S):
    """With no vault row there was nothing for _lock_vault to lock: every
    worker racing the first mint created a vault of its own and the coins
    split between them. Main's CI caught it twice (2, then 4 vaults) on a
    test that only won the race by luck before; this one runs the race on an
    empty table again and again."""
    for _ in range(6):
        with S() as db:
            db.execute(text(
                "TRUNCATE global_vault, user_coins RESTART IDENTITY CASCADE"))
            db.commit()
        _race(S, 8, lambda db: main._mint_signup_coins(db))
        assert _ledger(S) == (800, 800)


@pg_only
def test_concurrent_credits_to_one_wallet_conserve_coins(S):
    _seed_vault(S, 10)
    email = _email("wallet")
    with S() as db:
        _add_user(db, email)           # a wallet belongs to an account
        main._get_coin_row(db, email)
    _race(S, 8, lambda db: [
        main._credit_wallet_from_vault(db, email, 5) for _ in range(5)])
    assert _ledger(S) == (800, 1000)
    with S() as db:
        assert main._get_coin_row(db, email).coins == 200


@pg_only
def test_concurrent_syncs_pay_each_level_once(S):
    _seed_vault(S, 10)
    email = _email("traveller")
    with S() as db:
        _add_user(db, email)           # a wallet belongs to an account
    _race(S, 6, lambda db: main._sync_coins(db, email, 3))
    assert _ledger(S) == (1000 - 3 * main.COINS_PER_LEVEL, 1000)
    with S() as db:
        row = main._get_coin_row(db, email)
        assert (row.coins, row.paid_levels) == (15, 3)


@pg_only
def test_concurrent_settlements_reward_a_referral_once(S):
    _seed_vault(S, 10)
    referrer = _email("referrer")
    with S() as db:
        _add_user(db, referrer)        # a wallet belongs to an account
        main._get_coin_row(db, referrer)
        db.add(main.Referral(code="GOYO-RACE", referrer_email=referrer,
                             referred_email=_email("referred"),
                             created_at=datetime.now().isoformat(),
                             rewarded=False))
        db.commit()
    _race(S, 6, main._settle_referrals)
    assert _ledger(S) == (1000 - main.REFERRAL_REWARD, 1000)
    with S() as db:
        assert main._get_coin_row(db, referrer).coins == main.REFERRAL_REWARD


@pg_only
def test_concurrent_restores_return_the_wallet_once(S):
    _seed_vault(S, 10)           # the deleted wallet's 50 sit in here
    email = _email("returning")
    with S() as db:
        _add_user(db, email, status="Deleted")
        main._get_coin_row(db, email)
        # Filed for the account, as every deletion is since #99: an unbound
        # record is held for review, never restored.
        db.add(main.DeletedAccount(email=email, user_name="returning",
                                   user_id=main._account_id(db, email),
                                   deleted_at=datetime.now().isoformat(),
                                   coins_at_deletion=50,
                                   paid_levels_at_deletion=2,
                                   restored=False))
        db.commit()

    # Two sign-ins that both looked the record up before either restored it
    # -- the interleaving that matters; left to chance the threads tend to
    # run one after another and the race never shows.
    loaded = threading.Barrier(6)

    def sign_in(db):
        user = db.query(main.User).filter(main.User.email == email).first()
        rec = main._deletion_record(db, email)
        loaded.wait()
        if rec is not None:
            main._restore_account(db, user, rec)

    _race(S, 6, sign_in)
    assert _ledger(S) == (950, 1000)
    with S() as db:
        row = main._get_coin_row(db, email)
        assert (row.coins, row.paid_levels) == (50, 2)


@pg_only
def test_a_double_tapped_delete_records_the_wallet_once(S):
    """Both requests passed `status != "Deleted"` before either locked; the
    second then zeroed an empty wallet into a newer ledger record, and a
    restore -- which reads the newest record -- came back with nothing."""
    _seed_vault(S, 10)
    email = _email("leaving")
    with S() as db:
        _add_user(db, email)
        main._get_coin_row(db, email)
    with S() as db:
        assert main._credit_wallet_from_vault(db, email, 50)

    loaded = threading.Barrier(6)

    def delete(db):
        user = db.query(main.User).filter(main.User.email == email).first()
        loaded.wait()
        if user.status != "Deleted":       # the endpoints' own check
            main._soft_delete_account(db, user)

    _race(S, 6, delete)
    assert _ledger(S) == (1000, 1000)
    with S() as db:
        recs = db.query(main.DeletedAccount).filter(
            main.DeletedAccount.email == email).all()
        assert [r.coins_at_deletion for r in recs] == [50]
