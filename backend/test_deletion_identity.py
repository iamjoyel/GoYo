"""A deletion record is acted on only for the account it was filed for.

Signing back in to a deleted account used to pick the deletion record by
ADDRESS -- the newest open record for the email -- and then restore it, or
erase the account behind it, without asking whose record it was. The sweep
asked (#99's `_erase_held`); sign-in did not. And the erase itself, given a
record with no account id, fell back to whoever held the address now.

With legacy records (no `user_id`, from before #99) or an address that has had
more than one holder, that could pay one record's coin balance into another
account's wallet, or erase the address's current holder.

What must hold now, whichever caller asks (sign-in, the sweep, ledger expiry):
  * restore and erase act only on a record bound to the account asking, with
    nobody else on its address and no other open record beside it;
  * anything else -- unbound, bound elsewhere, ambiguous -- is held for review:
    no balance restored, no data erased, no ledger field changed, and the
    traveller is told so (403) rather than signed in or erased;
  * an Active holder of an address signs in normally whatever records it has;
  * `purge_personal_data` never finds an account by address;
  * a sweep racing sign-ins on Postgres still holds what is held, and still
    erases exactly once what is not.

Every test checks the coin ledger (total_minted == vault + wallets) is exactly
as it was for held records, and that the current holder's data is still there.
"""
import os
import sys
import threading
import uuid
from datetime import datetime, timedelta, timezone

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_deletion_identity.db")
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
from fastapi import HTTPException  # noqa: E402
from sqlalchemy import create_engine, text  # noqa: E402
from sqlalchemy.orm import sessionmaker  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

# Far enough out that nothing another test file leaves behind is due when the
# clock is stood past it -- only the records these tests make move.
DEADLINE = datetime(2031, 3, 1, 12, 0, 0, tzinfo=timezone.utc)
INSIDE = DEADLINE - timedelta(days=1)
LATE = DEADLINE + timedelta(days=1)
PASSWORD = "right-password-1"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _quiet(monkeypatch):
    # /api/auth/* is rate-limited process-wide; and main's maintenance thread,
    # started at import, would run the sweep under this file's frozen clock.
    monkeypatch.setattr(main, "run_scheduled_maintenance",
                        lambda force=False: {})
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()


def _email(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@identity.test"


def _at(moment, monkeypatch):
    monkeypatch.setattr(main, "_utcnow", lambda: moment)


def _account(db, email, *, coins=0, status="Active", name="Holder"):
    """An account with a password, one owned trip, and `coins` from the vault."""
    user = main.User(user_name="u_" + uuid.uuid4().hex[:10], email=email,
                     password=main.get_password_hash(PASSWORD), role="User",
                     status=status, first_name=name, joined="Oct 01, 2026",
                     )
    db.add(user)
    db.flush()
    db.add(main.SavedItinerary(user_email=email, name=f"{name} trip",
                               created_at=datetime.now().isoformat(),
                               payload_json="{}", plan_json="{}",
                               user_id=user.id, owner_state="owned"))
    db.commit()
    main._get_coin_row(db, email)
    if coins:
        while (main._get_vault(db).coins or 0) < coins:
            main._mint_signup_coins(db)
        assert main._credit_wallet_from_vault(db, email, coins)
    return user.id


def _delete(db, email, *, restore_until=DEADLINE):
    """Delete the account at `email` the real way; return its record's id."""
    user = db.query(main.User).filter(main.User.email == email).one()
    main._soft_delete_account(db, user)
    rec = (db.query(main.DeletedAccount)
           .filter(main.DeletedAccount.email == email)
           .order_by(main.DeletedAccount.id.desc()).first())
    rec.restore_until = restore_until.isoformat()
    db.commit()
    return rec.id


def _move(db, account_id, new_email):
    """The account changes address (an admin rename): its old address is free."""
    user = db.query(main.User).filter(main.User.id == account_id).one()
    user.email = new_email
    # The wallet goes with it, as a rename moves it (its address is unique).
    db.query(main.UserCoin).filter(main.UserCoin.user_id == account_id).update(
        {"user_email": new_email})
    db.commit()


def _coins(db):
    """(total_minted, vault, wallets by account) -- compared whole, so a held
    record that moved a single coin anywhere fails the test."""
    db.expire_all()
    v = main._get_vault(db)
    wallets = {w.user_id: w.coins or 0 for w in db.query(main.UserCoin).all()}
    return v.total_minted, v.coins, wallets


def _record(db, rec_id):
    db.expire_all()
    rec = db.query(main.DeletedAccount).filter(
        main.DeletedAccount.id == rec_id).one()
    return (rec.restored, rec.purged_at, rec.user_name, rec.coins_at_deletion,
            rec.paid_levels_at_deletion, rec.ledger_retired_at)


def _trips(db, account_id):
    return db.query(main.SavedItinerary).filter(
        main.SavedItinerary.user_id == account_id).count()


def _status(db, account_id):
    db.expire_all()
    user = db.query(main.User).filter(main.User.id == account_id).first()
    return user.status if user else None


def _audits(action, target):
    with main.SessionLocal() as db:
        return db.query(main.AuditLog).filter(
            main.AuditLog.action == action,
            main.AuditLog.target == target).count()


def _password(monkeypatch, email):
    return client.post("/api/auth/login",
                       json={"email": email, "password": PASSWORD})


def _google(monkeypatch, email):
    monkeypatch.setattr(
        main.id_token, "verify_oauth2_token",
        lambda token, request: {"email": email, "email_verified": True,
                                "name": "Fresh Start",
                                "iss": "https://accounts.google.com",
                                "aud": "any-client"})
    monkeypatch.setattr(main, "GOOGLE_CLIENT_IDS", [])
    return client.post("/api/auth/google", json={"id_token": "stand-in"})


def _apple(monkeypatch, email):
    monkeypatch.setattr(main, "_verify_apple_token",
                        lambda token: {"email": email, "email_verified": "true"})
    return client.post("/api/auth/apple", json={"identity_token": "stand-in"})


SIGN_INS = [pytest.param(_password, id="password"),
            pytest.param(_google, id="google"),
            pytest.param(_apple, id="apple")]


def _held(r):
    assert r.status_code == 403, r.text
    assert "review" in r.json()["detail"], r.text
    assert "token" not in r.json() and not r.json().get("session_token")


# ── An unbound (legacy) record ───────────────────────────────────────────────

@pytest.mark.parametrize("when", [INSIDE, LATE], ids=["inside", "late"])
@pytest.mark.parametrize("sign_in", SIGN_INS)
def test_an_unbound_record_is_held_at_sign_in(monkeypatch, sign_in, when):
    """No account id: nobody can prove the record is this account's, so it is
    neither restored (inside the window) nor erased (past it)."""
    email = _email("unbound")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=30)
        rid = _delete(db, email)
        db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == rid).update({"user_id": None})
        db.commit()
        coins, record = _coins(db), _record(db, rid)
    _at(when, monkeypatch)
    _held(sign_in(monkeypatch, email))
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert _record(db, rid) == record
        assert _status(db, uid) == "Deleted"
        assert _trips(db, uid) == 1
    assert _audits("account_restore_held", email) >= 1


def test_the_sweep_holds_an_unbound_record_past_its_deadline(monkeypatch):
    email = _email("unbound-sweep")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=30)
        rid = _delete(db, email)
        db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == rid).update({"user_id": None})
        db.commit()
        coins, record = _coins(db), _record(db, rid)
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert _record(db, rid) == record
        assert _status(db, uid) == "Deleted" and _trips(db, uid) == 1


# ── A record bound to another account ────────────────────────────────────────

def _someone_elses_record(db, email, *, coins=50):
    """Account C deleted at `email` with `coins`, then moved off it; account
    B now holds `email`, Deleted, with no record of its own (a legacy
    oddity: the shape the 2026-07-27 rename left). Returns (B, C, C's record)."""
    c = _account(db, email, coins=coins, name="Other")
    rid = _delete(db, email)
    _move(db, c, _email("moved"))
    b = _account(db, email, status="Deleted", name="Holder")
    return b, c, rid


@pytest.mark.parametrize("when", [INSIDE, LATE], ids=["inside", "late"])
@pytest.mark.parametrize("sign_in", SIGN_INS)
def test_a_record_of_another_account_never_pays_out_or_erases(
        monkeypatch, sign_in, when):
    """The old code took C's record as B's: inside the window it paid C's 50
    coins out of the vault into B's wallet; past it, it erased by C's id
    under B's address."""
    email = _email("mismatch")
    with main.SessionLocal() as db:
        b, c, rid = _someone_elses_record(db, email)
        coins, record = _coins(db), _record(db, rid)
    _at(when, monkeypatch)
    _held(sign_in(monkeypatch, email))
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert _coins(db)[2].get(b, 0) == 0
        assert _record(db, rid) == record
        assert _status(db, b) == "Deleted" and _trips(db, b) == 1
        assert _status(db, c) == "Deleted" and _trips(db, c) == 1


def test_the_shared_operations_refuse_a_record_of_another_account(monkeypatch):
    """Not just sign-in: restore and erase themselves check whose record it
    is, so no future caller can forget to."""
    email = _email("mismatch-ops")
    with main.SessionLocal() as db:
        b, c, rid = _someone_elses_record(db, email)
        coins, record = _coins(db), _record(db, rid)
    _at(INSIDE, monkeypatch)
    with main.SessionLocal() as db:
        holder = db.query(main.User).filter(main.User.id == b).one()
        rec = db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == rid).one()
        assert main._restore_account(db, holder, rec) is False
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        rec = main._lock_deletion_record(db, rid, b)
        assert rec is None          # locked by id AND account: not B's
        rec = main._lock_deletion_record(db, rid)
        assert main._erase_deleted_account(db, rec, b, via="test") is None
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert _record(db, rid) == record
        assert _trips(db, b) == 1 and _trips(db, c) == 1


def test_the_sweep_holds_a_record_whose_address_has_another_holder(
        monkeypatch):
    email = _email("mismatch-sweep")
    with main.SessionLocal() as db:
        b, c, rid = _someone_elses_record(db, email)
        coins, record = _coins(db), _record(db, rid)
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert _record(db, rid) == record
        assert _trips(db, b) == 1 and _trips(db, c) == 1


# ── Address reuse: an old deleted account, a new holder ──────────────────────

def _reused_address(db, email):
    """Account A deleted at `email` (40 coins in the vault for it), then moved
    off it; account B signs up there and earns 25. Returns (A, B, A's record)."""
    a = _account(db, email, coins=40, name="Former")
    rid = _delete(db, email)
    _move(db, a, _email("former"))
    b = _account(db, email, coins=25, name="Current")
    return a, b, rid


@pytest.mark.parametrize("sign_in", SIGN_INS)
def test_the_new_holder_signs_in_normally_past_the_old_deadline(
        monkeypatch, sign_in):
    email = _email("reuse")
    with main.SessionLocal() as db:
        a, b, rid = _reused_address(db, email)
        coins, record = _coins(db), _record(db, rid)
    _at(LATE, monkeypatch)
    r = sign_in(monkeypatch, email)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body.get("token") or body.get("session_token"), body
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert _coins(db)[2][b] == 25
        assert _record(db, rid) == record
        assert _status(db, b) == "Active" and _trips(db, b) == 1
        assert _status(db, a) == "Deleted" and _trips(db, a) == 1


def test_the_sweep_never_erases_the_new_holder(monkeypatch):
    email = _email("reuse-sweep")
    with main.SessionLocal() as db:
        a, b, rid = _reused_address(db, email)
        coins, record = _coins(db), _record(db, rid)
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert _record(db, rid) == record
        assert _status(db, b) == "Active" and _trips(db, b) == 1
        assert _trips(db, a) == 1
    assert _audits("account_purge_held", email) >= 1


def test_purge_never_finds_an_account_by_address():
    """The erase's last fallback: no account id, so it took whoever held the
    address now. It must be told the account, or erase no account at all."""
    email = _email("purge")
    with main.SessionLocal() as db:
        b = _account(db, email, coins=10)
        coins = _coins(db)
        with pytest.raises(RuntimeError):
            main.purge_personal_data(db, email)
        db.rollback()
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert _status(db, b) == "Active" and _trips(db, b) == 1


# ── Two open records for one email ───────────────────────────────────────────

def _two_records_one_account(db, email):
    a = _account(db, email, coins=40)
    first = _delete(db, email)
    db.add(main.DeletedAccount(
        email=email, user_id=a, user_name="dup", deleted_at=datetime.now()
        .isoformat(), restore_until=DEADLINE.isoformat(),
        ledger_expires_at=(DEADLINE + timedelta(days=1800)).isoformat(),
        coins_at_deletion=99, paid_levels_at_deletion=0, restored=False))
    db.commit()
    second = (db.query(main.DeletedAccount.id)
              .filter(main.DeletedAccount.email == email)
              .order_by(main.DeletedAccount.id.desc()).first()[0])
    return a, [first, second]


def _old_and_new_holder(db, email):
    a, b, old = _reused_address(db, email)
    new = _delete(db, email)       # the new holder deletes too
    return b, [old, new]


@pytest.mark.parametrize("make", [_two_records_one_account,
                                  _old_and_new_holder],
                         ids=["same-account", "old-and-new-holder"])
@pytest.mark.parametrize("when", [INSIDE, LATE], ids=["inside", "late"])
def test_two_open_records_for_one_email_are_held(monkeypatch, make, when):
    """Which record's coins, which record's deadline? Neither is guessed."""
    email = _email("two")
    with main.SessionLocal() as db:
        holder, rids = make(db, email)
        coins = _coins(db)
        records = [_record(db, r) for r in rids]
    _at(when, monkeypatch)
    _held(_password(monkeypatch, email))
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert [_record(db, r) for r in rids] == records
        assert _status(db, holder) == "Deleted" and _trips(db, holder) == 1


# ── The ordinary case still works ────────────────────────────────────────────

def test_a_bound_record_still_restores_beside_an_old_erased_one(monkeypatch):
    """An earlier holder whose erase finished is history, not ambiguity: the
    current holder's own record restores as #94 says."""
    email = _email("history")
    with main.SessionLocal() as db:
        a, b, old = _reused_address(db, email)
        rec = db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == old).one()
        rec.purged_at = datetime.now().isoformat()     # erased long ago
        db.commit()
        new = _delete(db, email)
        before = _coins(db)
    _at(INSIDE, monkeypatch)
    r = _password(monkeypatch, email)
    assert r.status_code == 200, r.text
    with main.SessionLocal() as db:
        total, vault, wallets = _coins(db)
        assert total == before[0] and vault == before[1] - 25
        assert wallets[b] == 25
        assert _record(db, new)[0] is True
        assert _record(db, old)[0] is False


# ── Real Postgres: the sweep racing sign-ins ─────────────────────────────────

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


@pytest.fixture
def S(pg_sessions):
    with pg_sessions() as db:
        db.execute(text(
            "TRUNCATE global_vault, user_coins, referrals, deleted_accounts, "
            "media_deletion_jobs, saved_itineraries, users "
            "RESTART IDENTITY CASCADE"))
        db.commit()
        for _ in range(10):
            main._mint_signup_coins(db)
    return pg_sessions


def _ledger(S):
    """total_minted == vault + wallets, and the whole state to compare."""
    with S() as db:
        v = db.query(main.GlobalVault).one()
        assert main._vault_verified(v)
        wallets = {w.user_id: w.coins or 0 for w in db.query(main.UserCoin)}
        assert v.total_minted == (v.coins or 0) + sum(wallets.values())
        return v.total_minted, v.coins, wallets


def _race(S, n, work):
    gate, errors, results = threading.Barrier(n), [], [None] * n

    def run(i):
        db = S()
        try:
            gate.wait()
            results[i] = work(db, i)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            db.close()

    threads = [threading.Thread(target=run, args=(i,)) for i in range(n)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=120)
    assert not any(t.is_alive() for t in threads), "a worker hung on the lock"
    assert not errors, errors
    return results


def _sign_in_or_sweep(account_id):
    def work(db, i):
        if i == 0:
            main.run_deletion_maintenance(db)
            return "swept"
        user = db.query(main.User).filter(main.User.id == account_id).first()
        if user is None:
            return "erased"
        try:
            return main._reactivate_on_signin(db, user)
        except HTTPException as exc:
            return "held" if exc.status_code == 403 else exc.status_code
    return work


@pg_only
@pytest.mark.parametrize("when", ["inside", "late"])
def test_sign_ins_racing_the_sweep_leave_a_held_record_alone(S, when):
    past = datetime.now(timezone.utc) - timedelta(seconds=1)
    until = past if when == "late" else past + timedelta(days=2)
    email = _email("pg-held")
    with S() as db:
        b, c, rid = _someone_elses_record(db, email)
        db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == rid).update(
                {"restore_until": until.isoformat()})
        db.commit()
        record = _record(db, rid)
    coins = _ledger(S)
    results = _race(S, 6, _sign_in_or_sweep(b))
    assert set(results[1:]) == {"held"}, results
    assert _ledger(S) == coins
    with S() as db:
        assert _record(db, rid) == record
        assert _trips(db, b) == 1 and _trips(db, c) == 1


@pg_only
def test_late_sign_ins_racing_the_sweep_erase_only_the_bound_account(
        S, monkeypatch):
    """Address reuse with the old erase long finished: the new holder's own
    late record is erased exactly once, by its account id, and the old record
    is never touched."""
    email = _email("pg-reuse")
    with S() as db:
        a, b, old = _reused_address(db, email)
        db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == old).update(
                {"purged_at": datetime.now().isoformat()})
        db.commit()
        new = _delete(db, email, restore_until=datetime.now(timezone.utc)
                      - timedelta(seconds=1))
        old_record = _record(db, old)
    erased, real = [], main.purge_personal_data
    monkeypatch.setattr(main, "purge_personal_data",
                        lambda db, e, *a: erased.append(a) or real(db, e, *a))
    results = _race(S, 6, _sign_in_or_sweep(b))
    assert set(results[1:]) == {"erased"}, results
    assert erased == [(b,)]
    total, vault, wallets = _ledger(S)
    with S() as db:
        assert _record(db, old) == old_record
        assert _record(db, new)[1]                    # purged_at set
        assert _status(db, b) is None and _trips(db, b) == 0
        assert _status(db, a) == "Deleted" and _trips(db, a) == 1
