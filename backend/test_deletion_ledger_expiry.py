"""The deletion ledger lasts up to 5 years, for every record, restored or not.

Privacy Policy section 9 (legalContent.js line 120, legal_pages.dart): "We may
retain a minimal record of a deleted account (such as the email and limited
coin-integrity data) for up to 5 years ... after which the email is treated as
new again." The delete-account page says the record "is purged automatically"
after 5 years.

The sweep skipped restored records before it looked at their age, so a record
whose account came back within 30 days kept its email and coin figures
forever. And the 5-year step erased by address -- `purge_personal_data(email)`
-- so a record whose erase was never stamped would, at expiry, erase whatever
account held that address by then: a later sign-up under the same email.

What must hold now:
  * each record carries its own UTC `ledger_expires_at`, and the sweep checks
    it before anything else;
  * an expired restored record goes on its own; the live account stays;
  * an expired record never erases an account that is live on its address;
  * an unrestored record whose erasure is unfinished is never dropped at
    expiry: its ledger role ends (coin figures gone, the address new again for
    sign-up) but the row stays as the pending erasure until cleanup succeeds;
  * sign-in racing that sweep still resolves to exactly one erase (Postgres).
"""
import os
import sys
import threading
import uuid
from datetime import datetime, timedelta, timezone

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_deletion_ledger_expiry.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
# main.py calls load_dotenv(); backend/.env holds real R2 keys on a developer
# machine, and the erase deletes uploads. See test_app_security.py.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

import pytest  # noqa: E402
from sqlalchemy import create_engine, text  # noqa: E402
from sqlalchemy.orm import sessionmaker  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

# Far enough out that nothing another test file leaves behind is due, so the
# frozen clock below only moves the records these tests make.
EXPIRY = datetime(2032, 6, 1, 12, 0, 0, tzinfo=timezone.utc)
FIVE_YEARS = timedelta(days=main.DELETED_RETENTION_YEARS * 365)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clear_limiters():
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()


def _email(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@ledger.test"


def _at(moment, monkeypatch):
    monkeypatch.setattr(main, "_utcnow", lambda: moment)


def _account(db, email, first_name="Oldname"):
    user = main.User(user_name="u_" + uuid.uuid4().hex[:10], email=email,
                     password="x", role="User", status="Active",
                     first_name=first_name, joined="Oct 01, 2026")
    db.add(user)
    db.commit()
    # Owned by the account, as every write now files it (account-id rows).
    db.add(main.SavedItinerary(user_id=user.id, user_email=email,
                               name=f"{first_name} trip",
                               created_at=datetime.now().isoformat(),
                               payload_json="{}", plan_json="{}"))
    db.commit()
    return user.id


def _delete(db, email, *, restore_until, ledger_expires_at, coins=20):
    """Delete the account the real way, then set the two deadlines."""
    if (main._get_vault(db).coins or 0) < coins:
        main._mint_signup_coins(db)
    main._get_coin_row(db, email)
    assert main._credit_wallet_from_vault(db, email, coins)
    user = db.query(main.User).filter(main.User.email == email).one()
    main._soft_delete_account(db, user)
    rec = (db.query(main.DeletedAccount)
           .filter(main.DeletedAccount.email == email)
           .order_by(main.DeletedAccount.id.desc()).first())
    rec.restore_until = restore_until.isoformat()
    rec.ledger_expires_at = ledger_expires_at.isoformat()
    db.commit()
    return rec.id


def _records(db, email):
    return (db.query(main.DeletedAccount)
            .filter(main.DeletedAccount.email == email).all())


def _trips(db, email):
    return db.query(main.SavedItinerary).filter(
        main.SavedItinerary.user_email == email).count()


def _sweep():
    with main.SessionLocal() as db:
        return main.run_deletion_maintenance(db)


def _media_jobs():
    """The hourly media worker, run now: an erased account's photos and voice
    clips are only gone once its deletion jobs close (local disk has no CDN)."""
    with main.SessionLocal() as db:
        return main.run_media_deletion_jobs(db)


# ── Each record's own expiry ─────────────────────────────────────────────────

def test_deleting_an_account_stores_its_own_utc_ledger_expiry(monkeypatch):
    now = datetime(2026, 11, 20, 8, 30, tzinfo=timezone.utc)
    _at(now, monkeypatch)
    email = _email("leaving")
    with main.SessionLocal() as db:
        _account(db, email)
        main._get_coin_row(db, email)
        user = db.query(main.User).filter(main.User.email == email).one()
        main._soft_delete_account(db, user)
        rec = _records(db, email)[0]
        stored = datetime.fromisoformat(rec.ledger_expires_at)
        assert stored.utcoffset() == timedelta(0), rec.ledger_expires_at
        assert stored == now + FIVE_YEARS


def test_existing_records_get_a_ledger_expiry_from_their_deletion_time():
    email = _email("legacy")
    deleted = datetime(2026, 11, 1, 9, 15, 0)      # naive, server-local
    with main.SessionLocal() as db:
        db.add(main.DeletedAccount(email=email, deleted_at=deleted.isoformat(),
                                   restored=True))
        db.commit()
    main.backfill_deletion_deadlines()
    main.backfill_deletion_deadlines()             # a second worker
    with main.SessionLocal() as db:
        rec = _records(db, email)[0]
        assert datetime.fromisoformat(rec.ledger_expires_at) == (
            deleted.astimezone(timezone.utc) + FIVE_YEARS)


# ── Restored accounts ────────────────────────────────────────────────────────

def test_a_restored_accounts_record_expires_and_the_account_stays(monkeypatch):
    email = _email("restored")
    with main.SessionLocal() as db:
        _account(db, email)
        _delete(db, email, restore_until=EXPIRY - FIVE_YEARS + timedelta(days=30),
                ledger_expires_at=EXPIRY)
        user = db.query(main.User).filter(main.User.email == email).one()
        rec = _records(db, email)[0]
        _at(EXPIRY - FIVE_YEARS + timedelta(days=3), monkeypatch)
        assert main._restore_account(db, user, rec) is True

    _at(EXPIRY - timedelta(seconds=1), monkeypatch)
    _sweep()
    with main.SessionLocal() as db:
        assert len(_records(db, email)) == 1          # not yet

    _at(EXPIRY + timedelta(seconds=1), monkeypatch)
    _sweep()
    with main.SessionLocal() as db:
        assert _records(db, email) == []              # the history is gone
        user = db.query(main.User).filter(main.User.email == email).one()
        assert user.status == "Active" and user.first_name == "Oldname"
        assert _trips(db, email) == 1                 # and nothing else
        assert main._get_coin_row(db, email).coins == 20


def test_only_the_expired_record_goes_when_a_restored_account_is_deleted_again(
        monkeypatch):
    email = _email("twice")
    with main.SessionLocal() as db:
        _account(db, email)
        _delete(db, email, restore_until=EXPIRY - FIVE_YEARS + timedelta(days=30),
                ledger_expires_at=EXPIRY)
        _at(EXPIRY - FIVE_YEARS + timedelta(days=3), monkeypatch)
        user = db.query(main.User).filter(main.User.email == email).one()
        assert main._restore_account(db, user, _records(db, email)[0])
        # Deleted a second time, much later: its own record, its own clock.
        later = _delete(db, email, restore_until=EXPIRY + timedelta(days=30),
                        ledger_expires_at=EXPIRY + FIVE_YEARS)
    _at(EXPIRY + timedelta(seconds=1), monkeypatch)
    _sweep()
    with main.SessionLocal() as db:
        assert [r.id for r in _records(db, email)] == [later]
        assert db.query(main.User).filter(
            main.User.email == email).one().status == "Deleted"


# ── An address reused by a later account ─────────────────────────────────────

def test_a_later_account_on_the_same_address_survives_the_old_record_expiring(
        monkeypatch):
    email = _email("reused")
    with main.SessionLocal() as db:
        _account(db, email)
        _delete(db, email, restore_until=EXPIRY - FIVE_YEARS + timedelta(days=30),
                ledger_expires_at=EXPIRY)
    _at(EXPIRY - FIVE_YEARS + timedelta(days=40), monkeypatch)
    _sweep()                                          # day 40: erased
    _media_jobs()
    with main.SessionLocal() as db:
        assert _records(db, email)[0].purged_at
        _account(db, email, first_name="Newname")     # a fresh sign-up

    _at(EXPIRY + timedelta(seconds=1), monkeypatch)
    _sweep()
    with main.SessionLocal() as db:
        assert _records(db, email) == []
        user = db.query(main.User).filter(main.User.email == email).one()
        assert user.status == "Active" and user.first_name == "Newname"
        assert _trips(db, email) == 1


def test_an_unstamped_old_record_never_erases_the_live_account_on_its_address():
    """Before the erase and its stamp shared a commit, a crash between them left
    a record unstamped although the account was gone; the address could then
    be signed up again. Erasing "by address" at expiry -- or at day 30 -- then
    erased the NEW account."""
    for age_days in (40, 6 * 365):
        email = _email(f"unstamped-{age_days}")
        with main.SessionLocal() as db:
            _account(db, email, first_name="Newname")
            db.add(main.DeletedAccount(
                email=email, restored=False, purged_at=None,
                deleted_at=(datetime.now()
                            - timedelta(days=age_days)).isoformat()))
            db.commit()
        _sweep()
        with main.SessionLocal() as db:
            user = db.query(main.User).filter(main.User.email == email).one()
            assert user.status == "Active" and user.first_name == "Newname"
            assert _trips(db, email) == 1, age_days


# ── Unfinished erasure ───────────────────────────────────────────────────────

def test_an_unfinished_erasure_survives_the_ledger_expiring(monkeypatch):
    email = _email("unfinished")
    with main.SessionLocal() as db:
        _account(db, email)
        _delete(db, email, restore_until=EXPIRY - FIVE_YEARS + timedelta(days=30),
                ledger_expires_at=EXPIRY)

    def boom(db, e, *a):
        raise RuntimeError("storage unreachable")
    monkeypatch.setattr(main, "purge_personal_data", boom)
    _at(EXPIRY + timedelta(seconds=1), monkeypatch)
    _sweep()
    with main.SessionLocal() as db:
        (rec,) = _records(db, email)          # the cleanup is still tracked
        assert rec.purged_at is None and rec.ledger_retired_at
        # ...but its ledger duty is over: no coin figures, and the address no
        # longer counts as known to the sign-up mint.
        assert (rec.coins_at_deletion, rec.paid_levels_at_deletion) == (0, 0)
        assert main._deletion_record(db, email) is None
        assert _trips(db, email) == 1         # nothing was half-dropped

    monkeypatch.undo()
    _at(EXPIRY + timedelta(days=1), monkeypatch)
    _sweep()                                  # storage is back: rows erased
    with main.SessionLocal() as db:
        # The rows are gone, but the media jobs are still open, so the
        # record stays as the cleanup owed.
        (rec,) = _records(db, email)
        assert rec.purged_at and main.account_media_state(db, rec) == "pending"
    _media_jobs()
    _sweep()
    with main.SessionLocal() as db:
        assert _records(db, email) == []
        assert _trips(db, email) == 0
        assert db.query(main.User).filter(main.User.email == email).count() == 0


def test_open_media_jobs_keep_the_record_until_they_close(monkeypatch):
    """Erased rows but photos still to delete (account_media_state "pending",
    PR #93): the ledger retires at 5 years, the record stays as the cleanup
    owed, and goes once the media worker closes its jobs."""
    email = _email("media")
    with main.SessionLocal() as db:
        _account(db, email)
        _delete(db, email, restore_until=EXPIRY - FIVE_YEARS + timedelta(days=30),
                ledger_expires_at=EXPIRY)
    _at(EXPIRY - FIVE_YEARS + timedelta(days=40), monkeypatch)
    _sweep()                                  # erased; jobs not run yet
    _at(EXPIRY + timedelta(seconds=1), monkeypatch)
    _sweep()
    with main.SessionLocal() as db:
        (rec,) = _records(db, email)
        assert main.account_media_state(db, rec) == "pending"
        assert rec.ledger_retired_at and rec.coins_at_deletion == 0
        assert main._deletion_record(db, email) is None
    _media_jobs()
    _sweep()
    with main.SessionLocal() as db:
        assert _records(db, email) == []


# ── Real Postgres: sign-in racing the expiry sweep ───────────────────────────

pg_only = pytest.mark.skipif(
    not os.getenv("GOYO_TEST_POSTGRES_URL"),
    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")


@pytest.fixture(scope="module")
def pg_sessions():
    engine = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"],
                           pool_size=20, max_overflow=10)
    main.Base.metadata.create_all(engine)
    with engine.connect() as conn:       # create_all adds no column
        main._run_additive_migrations(conn, is_sqlite=False)
    yield sessionmaker(bind=engine, autoflush=False)
    engine.dispose()


@pg_only
def test_sign_ins_racing_the_expiry_sweep_erase_once(pg_sessions, monkeypatch):
    S = pg_sessions
    with S() as db:
        db.execute(text(
            "TRUNCATE global_vault, user_coins, referrals, deleted_accounts, "
            "saved_itineraries, users RESTART IDENTITY CASCADE"))
        db.commit()
        for _ in range(10):
            main._mint_signup_coins(db)
        email = _email("pg-expiry")
        _account(db, email)
        past = datetime.now(timezone.utc) - timedelta(seconds=1)
        _delete(db, email, restore_until=past, ledger_expires_at=past)

    erased, real = [], main.purge_personal_data
    monkeypatch.setattr(main, "purge_personal_data",
                        lambda db, e, *a: erased.append(e) or real(db, e, *a))
    gate, errors, results = threading.Barrier(6), [], [None] * 6

    def run(i):
        db = S()
        try:
            user = db.query(main.User).filter(main.User.email == email).first()
            gate.wait()
            if i == 0:
                main.run_deletion_maintenance(db)
            elif user is not None:
                results[i] = main._reactivate_on_signin(db, user)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            db.close()

    threads = [threading.Thread(target=run, args=(i,)) for i in range(6)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=120)
    assert not any(t.is_alive() for t in threads)
    assert not errors, errors
    assert set(results[1:]) == {"erased"}, results
    assert erased.count(email) == 1
    with S() as db:
        assert db.query(main.User).filter(main.User.email == email).count() == 0
        assert _trips(db, email) == 0
        v = db.query(main.GlobalVault).one()
        held = v.coins + sum(w.coins or 0 for w in db.query(main.UserCoin))
        assert v.total_minted == held == 1000
