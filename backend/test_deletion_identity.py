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
import json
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
import erasure_leftovers_check as leftovers  # noqa: E402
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


# ── Binding a legacy record needs evidence of whose it was ────────────────────
# The daily ownership backfill used to bind any unbound record to the sole
# current holder of its address if that holder was Deleted -- whether or not
# they held the address when the record was made. A later holder deleting
# their own account made an old record "bindable", and once bound wrongly the
# ID check above passes. Binding now needs the deletion to fall inside the
# holder's time on the address; anything else is held, with a reason, for good.

def _legacy_record(db, email, deleted_at, *, coins=0):
    rec = main.DeletedAccount(email=email, user_name="legacy",
                              deleted_at=deleted_at, coins_at_deletion=coins,
                              restore_until=DEADLINE.isoformat(),
                              ledger_expires_at=(DEADLINE + timedelta(days=1800))
                              .isoformat(),
                              restored=False)
    db.add(rec)
    db.commit()
    return rec.id


def _holder(db, email, *, joined, status="Deleted", email_since=None):
    user = main.User(user_name="u_" + uuid.uuid4().hex[:10], email=email,
                     password="x", role="User", status=status,
                     joined=joined, email_since=email_since)
    db.add(user)
    db.commit()
    return user.id


def _bind(db):
    out = main.backfill_account_ownership(db)
    db.expire_all()
    return out


def _binding(db, rec_id):
    db.expire_all()
    rec = db.query(main.DeletedAccount).filter(
        main.DeletedAccount.id == rec_id).one()
    return rec.user_id, rec.held_reason


def test_an_old_record_is_not_bound_to_a_later_holder_who_deletes():
    """Two generations on one address: the old record was left unbound (its
    account long gone); the new holder signs up later, then deletes. The old
    record must not become theirs."""
    email = _email("generations")
    with main.SessionLocal() as db:
        old = _legacy_record(db, email, "2026-08-01T10:00:00", coins=70)
        _bind(db)                           # nobody holds it: held, for good
        assert _binding(db, old) == (None, "no_account")
        b = _holder(db, email, joined="Oct 05, 2026", status="Active")
        _bind(db)
        main._soft_delete_account(
            db, db.query(main.User).filter(main.User.id == b).one())
        _bind(db)
        assert _binding(db, old) == (None, "no_account")
        own = (db.query(main.DeletedAccount.id)
               .filter(main.DeletedAccount.user_id == b).one()[0])
        assert _binding(db, own) == (b, None)


def test_an_old_record_left_undecided_is_not_bound_once_the_holder_deletes():
    """The same two generations, met for the first time after the new holder
    deleted (a record the previous build had left unbound): the deletion
    predates the holder, so it is held, not bound."""
    email = _email("generations-late")
    with main.SessionLocal() as db:
        old = _legacy_record(db, email, "2026-08-01T10:00:00", coins=70)
        _holder(db, email, joined="Oct 05, 2026")
        _bind(db)
        assert _binding(db, old) == (None, "predates_account")


def test_a_record_that_predates_the_current_account_is_held():
    email = _email("predates")
    with main.SessionLocal() as db:
        rid = _legacy_record(db, email, "2026-09-30T23:00:00")
        _holder(db, email, joined="Oct 05, 2026")
        _bind(db)
        assert _binding(db, rid) == (None, "predates_account")


def test_a_record_from_the_holders_first_day_is_not_proof():
    email = _email("same-day")
    with main.SessionLocal() as db:
        rid = _legacy_record(db, email, "2026-10-05T20:00:00")
        _holder(db, email, joined="Oct 05, 2026")
        _bind(db)
        assert _binding(db, rid) == (None, "unproven_same_day")


def test_a_precise_start_settles_the_same_day():
    """email_since (since #99) is to the second: a deletion after it is the
    holder's own, one before it is not."""
    email, early = _email("precise"), _email("precise-early")
    start = datetime(2026, 10, 5, 12, 0, 0).timestamp()
    with main.SessionLocal() as db:
        after = _legacy_record(db, email, "2026-10-05T13:00:00")
        u = _holder(db, email, joined="Oct 05, 2026", email_since=int(start))
        before = _legacy_record(db, early, "2026-10-05T11:00:00")
        _holder(db, early, joined="Oct 05, 2026", email_since=int(start))
        _bind(db)
        assert _binding(db, after) == (u, None)
        assert _binding(db, before) == (None, "predates_account")


def test_an_address_event_dates_the_holders_arrival():
    """A rename into the address is recorded in address_events to the second:
    a deletion before that moment, the same day, belonged to someone else."""
    email = _email("arrived")
    with main.SessionLocal() as db:
        rid = _legacy_record(db, email, "2026-10-20T08:00:00")
        u = _holder(db, email, joined="Oct 05, 2026")
        db.add(main.AddressEvent(address=email.upper(), kind="acquired",
                                 user_id=u, at=datetime(2026, 10, 20, 9, 0)
                                 .timestamp()))
        db.commit()
        _bind(db)
        assert _binding(db, rid) == (None, "predates_account")


def test_an_old_same_day_binding_is_flagged_too():
    email = _email("suspect-day")
    with main.SessionLocal() as db:
        u = _holder(db, email, joined="Oct 05, 2026")
        rid = _legacy_record(db, email, "2026-10-05T20:00:00")
        db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == rid).update({"user_id": u})
        db.commit()
        _bind(db)
        assert _binding(db, rid) == (u, "bound_but_unproven_same_day")


def test_clear_evidence_still_binds():
    email = _email("evidence")
    with main.SessionLocal() as db:
        u = _holder(db, email, joined="Oct 05, 2026")
        rid = _legacy_record(db, email, "2026-10-20T09:00:00")
        _bind(db)
        assert _binding(db, rid) == (u, None)


def test_an_undated_record_or_two_for_one_holder_are_held():
    undated, twice = _email("undated"), _email("twice")
    with main.SessionLocal() as db:
        _holder(db, undated, joined="Oct 05, 2026")
        u = _legacy_record(db, undated, None)
        _holder(db, twice, joined="Oct 05, 2026")
        t1 = _legacy_record(db, twice, "2026-10-20T09:00:00")
        t2 = _legacy_record(db, twice, "2026-10-21T09:00:00")
        _bind(db)
        assert _binding(db, u) == (None, "undated_deletion")
        assert _binding(db, t1) == (None, "several_records")
        assert _binding(db, t2) == (None, "several_records")


def test_a_held_record_stays_held_whatever_changes_later():
    """Held is decided once. Later account changes -- the holder going, a new
    one arriving, the new one deleting -- never turn it into a binding."""
    email = _email("monotone")
    with main.SessionLocal() as db:
        rid = _legacy_record(db, email, "2026-10-20T09:00:00")
        a = _holder(db, email, joined="Oct 05, 2026", status="Active")
        _bind(db)
        assert _binding(db, rid) == (None, "holder_not_deleted")
        # The holder is deleted now -- exactly what made the old rule bind.
        db.query(main.User).filter(main.User.id == a).update(
            {"status": "Deleted"})
        db.commit()
        _bind(db)
        _bind(db)
        assert _binding(db, rid) == (None, "holder_not_deleted")


def test_a_wrong_binding_already_made_is_flagged_and_held_not_undone(
        monkeypatch):
    """The old rule's work: a record bound to an account that took the address
    after the deletion. It keeps its user_id (nothing is unbound by machine),
    gets a reason, and the lifecycle leaves it alone."""
    email = _email("suspect")
    with main.SessionLocal() as db:
        b = _account(db, email, coins=15, status="Deleted")
        db.query(main.User).filter(main.User.id == b).update(
            {"joined": "Oct 05, 2026"})
        db.commit()
        rid = _legacy_record(db, email, "2026-08-01T10:00:00", coins=70)
        db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == rid).update({"user_id": b})
        db.commit()
        _bind(db)
        assert _binding(db, rid) == (b, "bound_but_predates_account")
        coins, record = _coins(db), _record(db, rid)
    for when in (INSIDE, LATE):
        _at(when, monkeypatch)
        _held(_password(monkeypatch, email))
        with main.SessionLocal() as db:
            main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        # Vault and this account's wallet only: the backfill above rightly
        # bound earlier tests' records, and this sweep erases those accounts.
        total, vault, wallets = _coins(db)
        assert (total, vault) == coins[:2]
        assert wallets.get(b) == coins[2].get(b)
        assert _record(db, rid) == record
        assert _status(db, b) == "Deleted" and _trips(db, b) == 1


def test_an_erase_never_runs_for_an_account_that_is_not_deleted(monkeypatch):
    """However a record came to be bound, erasing an Active account is never
    what it means."""
    email = _email("active")
    with main.SessionLocal() as db:
        a = _account(db, email, coins=10)
        rid = _legacy_record(db, email, "2026-10-20T09:00:00")
        db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == rid).update({"user_id": a})
        db.commit()
        coins, record = _coins(db), _record(db, rid)
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        assert _coins(db) == coins
        assert _record(db, rid) == record
        assert _status(db, a) == "Active" and _trips(db, a) == 1


# ── An address stored with capitals ──────────────────────────────────────────
# users.email and the Connect tables did not always lower-case what they were
# given. The purge lower-cases its address, so a table compared with plain ==
# kept an older account's rows for good: its one-to-one chats, their keys, and
# the voice notes and photos only those rows could name.

# Every address column the purge erases by, or takes the address out of.
_PURGED_ADDRESSES = [
    (main.ConnectProfile, "user_email"),
    (main.ConnectMatch, "user_a"), (main.ConnectMatch, "user_b"),
    (main.ConnectMessage, "sender_email"),
    (main.ChatKey, "user_email"), (main.UserMasterKey, "user_email"),
    (main.SwipeAction, "swiper_email"), (main.SwipeAction, "target_email"),
    (main.IntroMessage, "sender_email"), (main.IntroMessage, "target_email"),
    (main.ConnectBlock, "blocker_email"), (main.ConnectBlock, "blocked_email"),
    (main.ConnectImageHash, "user_email"),
    (main.ConnectNotification, "user_email"),
    (main.ConnectReport, "reported_email"),
    (main.ConnectReport, "reporter_email"),
    (main.MeshReport, "reporter_email"),
    (main.ConnectMute, "user_email"),
    (main.NearbyDeviceKey, "user_email"),
    (main.NearbyKeyChallenge, "user_email"),
    (main.NearbyPreference, "user_email"),
    (main.NearbyBlock, "blocker_email"), (main.NearbyBlock, "blocked_email"),
    (main.NearbyLinkConsent, "uploaded_by"),
    (main.SafetyReport, "reported_email"),
    (main.SafetyReport, "reporter_email"),
    (main.RiskSignal, "subject_email"),
    (main.ModerationAction, "subject_email"),
    (main.ModerationAppeal, "user_email"),
    (main.SupportMessage, "user_email"), (main.SupportThread, "user_email"),
    (main.PushDevice, "user_email"),
    (main.LoginCode, "email"), (main.DeletionRequest, "email"),
    (main.Referral, "referrer_email"), (main.Referral, "referred_email"),
    (main.Place, "created_by"),
]
# Where a row must also name somebody else, or be unique in some other way.
_OTHER_SIDE = {"user_a": "user_b", "user_b": "user_a",
               "swiper_email": "target_email", "target_email": "swiper_email",
               "sender_email": "target_email",
               "blocker_email": "blocked_email",
               "blocked_email": "blocker_email",
               "reporter_email": "reported_email",
               "reported_email": "reporter_email",
               "referrer_email": "referred_email",
               "referred_email": "referrer_email"}
_UNIQUE = {"ed_pub", "x_pub", "nonce", "blocked_key", "consent_id",
           "client_report_id", "token"}
_NUMBERS = {"action_id", "match_id"}


_PLANTED = []      # (address, chat id) of every _rows_at call in this test


@pytest.fixture(autouse=True)
def _unplant():
    """CI's later files count reports, messages and referrals in this same
    database: what _rows_at made and an erase rightly left must go."""
    yield
    if not _PLANTED:
        return
    with main.SessionLocal() as db:
        for address, chat_id in _PLANTED:
            for model in (main.ConnectMessage, main.ChatKey):
                db.query(model).filter(model.match_id == chat_id).delete()
            for model, col in _PURGED_ADDRESSES:
                db.query(model).filter(getattr(model, col) == address).delete()
        # An erase keeps reports its account made, without the reporter.
        for model in (main.ConnectReport, main.MeshReport, main.SafetyReport):
            db.query(model).filter(
                model.reporter_email.like("deleted-user%@goyo.invalid"),
                model.created_at.is_(None)).delete()
        db.query(main.Place).filter(main.Place.place_name == "Planted").delete()
        db.commit()
    _PLANTED.clear()


def _rows_at(db, address):
    """One row in each of those columns, under exactly this spelling, and a
    chat with a voice note from each side. Returns the chat's id and the
    storage keys of everything the account uploaded."""
    for model, col in _PURGED_ADDRESSES:
        columns = model.__table__.columns.keys()
        row = {col: address}
        other = _OTHER_SIDE.get(col)
        if other in columns:
            row[other] = _email("friend")
        row.update({c: uuid.uuid4().hex for c in _UNIQUE & set(columns)})
        row.update({c: uuid.uuid4().int % 10**9 + 10**9
                    for c in _NUMBERS & set(columns)})
        if model is main.Place:
            row.update(place_name="Planted", status="approved",
                       latitude=uuid.uuid4().int % 10**6 / 10**5,
                       longitude=uuid.uuid4().int % 10**6 / 10**5)
        db.add(model(**row))
    db.flush()
    photos = [uuid.uuid4().hex for _ in range(3)]
    profile = db.query(main.ConnectProfile).filter(
        main.ConnectProfile.user_email == address).one()
    profile.main_image_url, profile.profile_image_url, \
        profile.traveler_image_url = [f"/uploads/{p}.jpg" for p in photos]
    friend = _email("friend")
    chat = main.ConnectMatch(user_a=address, user_b=friend)
    db.add(chat)
    db.flush()
    keys = {f"{p}.jpg" for p in photos}
    for who in (address, friend):
        voice = f"voice/{uuid.uuid4().hex}.bin"
        keys.add(voice)
        db.add(main.ConnectMessage(match_id=chat.id, sender_email=who,
                                   text="hi", audio_url=f"/uploads/{voice}",
                                   created_at=main._now_str()))
        db.add(main.ChatKey(match_id=chat.id, user_email=who,
                            wrapped_key="k"))
    db.commit()
    _PLANTED.append((address, chat.id))
    return chat.id, keys


def _left_at(db, address):
    """Which of those columns still hold exactly this spelling."""
    db.expire_all()
    return {f"{m.__tablename__}.{c}" for m, c in _PURGED_ADDRESSES
            if db.query(m).filter(getattr(m, c) == address).count()}


def _all_columns():
    return {f"{m.__tablename__}.{c}" for m, c in _PURGED_ADDRESSES}


def _chat_left(db, chat_id):
    return (db.query(main.ConnectMessage).filter(
                main.ConnectMessage.match_id == chat_id).count(),
            db.query(main.ChatKey).filter(
                main.ChatKey.match_id == chat_id).count())


def _queued_keys(db, rec_id):
    return {k for (keys,) in db.query(main.MediaDeletionJob.all_keys).filter(
                main.MediaDeletionJob.deleted_account_id == rec_id)
            for k in json.loads(keys)}


@pytest.mark.parametrize("spelling", [str.lower, str.title],
                         ids=["lower", "capitals"])
def test_an_erase_takes_every_row_however_the_address_was_typed(
        monkeypatch, spelling):
    email = spelling(_email("typed"))
    with main.SessionLocal() as db:
        a = _account(db, email)
        rid = _delete(db, email)
        chat, keys = _rows_at(db, email)
        bystander = _email("bystander")
        kept_chat, kept_keys = _rows_at(db, bystander)
        assert _left_at(db, email) == _all_columns()
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        assert _status(db, a) is None and _record(db, rid)[1]
        assert _left_at(db, email) == set()
        assert _chat_left(db, chat) == (0, 0)
        queued = _queued_keys(db, rid)
        assert keys <= queued
        assert _left_at(db, bystander) == _all_columns()
        assert _chat_left(db, kept_chat) == (2, 2)
        assert not kept_keys & queued


def test_an_erase_takes_both_profiles_of_an_address_typed_two_ways(monkeypatch):
    """The unique index on a profile's address tells the spellings apart, so
    one account can have a profile, with its photos, under each."""
    email = _email("two-ways").title()
    with main.SessionLocal() as db:
        _account(db, email)
        rid = _delete(db, email)
        _, old = _rows_at(db, email)
        _, new = _rows_at(db, email.lower())
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        assert _left_at(db, email) == _left_at(db, email.lower()) == set()
        assert old | new <= _queued_keys(db, rid)


@pytest.mark.parametrize("mine, theirs", [(str.lower, str.title),
                                          (str.upper, str.title)],
                         ids=["lower", "neither-lower"])
def test_an_erase_leaves_a_case_twins_rows_alone(monkeypatch, legacy_case_twins,
                                                 mine, theirs):
    """Two legacy accounts can differ only by case. Ignoring case must not
    take the other one's rows with it."""
    email = _email("twin")
    mine, theirs = mine(email), theirs(email)
    with main.SessionLocal() as db:
        a, b = _account(db, mine), _account(db, theirs)
        rid = _delete(db, mine)
        chat, keys = _rows_at(db, mine)
        kept_chat, kept_keys = _rows_at(db, theirs)
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        assert _status(db, a) is None and _status(db, b) == "Active"
        assert _left_at(db, mine) == set()
        assert _chat_left(db, chat) == (0, 0)
        assert _left_at(db, theirs) == _all_columns()
        assert _chat_left(db, kept_chat) == (2, 2)
        queued = _queued_keys(db, rid)
        assert keys <= queued and not kept_keys & queued


def test_purge_without_an_account_refuses_an_address_two_accounts_share(
        legacy_case_twins):
    """_account_id does not guess between two mixed-case holders, so it finds
    none -- which must not read as an address nobody holds."""
    email = _email("shared")
    with main.SessionLocal() as db:
        _account(db, email.title()), _account(db, email.upper())
        _rows_at(db, email.title())
        with pytest.raises(RuntimeError):
            main.purge_personal_data(db, email)
        db.rollback()
        assert _left_at(db, email.title()) == _all_columns()


def test_erased_travellers_who_reported_the_same_person_do_not_collide(
        monkeypatch):
    """Connect keeps one report per reporter and person. Every erased reporter
    was renamed to the same address, so the second one's erase broke that rule
    and rolled back, every day, for good."""
    reported = _email("reported")
    first, second = _email("first"), _email("second").title()
    # The second reported them under both spellings of its own address, and
    # one more reporter was erased before each report had a name of its own.
    reporters = {main.ANONYMOUS_ACTOR: "earlier", first: "first",
                 second: "second", second.lower(): "second again"}
    with main.SessionLocal() as db:
        accounts = [_account(db, first), _account(db, second)]
        records = [_delete(db, first), _delete(db, second)]
        for who, reason in reporters.items():
            db.add(main.ConnectReport(reporter_email=who, reason=reason,
                                      reported_email=reported,
                                      created_at=main._now_str()))
        db.commit()
        _PLANTED.append((reported, -1))
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    with main.SessionLocal() as db:
        assert [_status(db, a) for a in accounts] == [None, None]
        assert all(_record(db, rid)[1] for rid in records)
        kept = db.query(main.ConnectReport).filter(
            main.ConnectReport.reported_email == reported).all()
        assert {k.reason for k in kept} == set(reporters.values())
        assert all(k.reporter_email.endswith("@goyo.invalid") for k in kept)


# ── erasure_leftovers_check.py: what earlier erases missed ───────────────────

def _found(rec_id):
    """What the check says of one record: (its leftovers, not judged, overdue)."""
    with main.engine.connect() as conn:
        found = leftovers.find(conn)
    return (found["leftovers"].get(rec_id), rec_id in found["reused"],
            rec_id in {r["id"] for r in found["overdue"]})


def _erased_before_the_fix(db, email):
    """An account erased when rows typed in capitals were still missed."""
    account = _account(db, email)
    rid = _delete(db, email)
    db.query(main.DeletedAccount).filter(main.DeletedAccount.id == rid).update(
        {"purged_at": "2026-11-01T00:00:00"})
    for model in (main.SavedItinerary, main.UserCoin):
        db.query(model).filter(model.user_id == account).delete()
    db.query(main.User).filter(main.User.id == account).delete()
    db.commit()
    return rid


def test_the_check_finds_every_row_and_file_an_erase_missed(capsys):
    email = _email("missed").title()
    with main.SessionLocal() as db:
        rid = _erased_before_the_fix(db, email)
        assert _found(rid) == (None, False, False)
        _rows_at(db, email)
    found, reused, _ = _found(rid)
    assert not reused
    # A login code is not one: anybody can ask for a code after the erase.
    assert _all_columns() - {"login_codes.email"} == set(found["rows"])
    # The planted chat, its two messages and its two keys, whoever wrote them.
    assert found["chat_messages"] == 2
    assert found["files"] == 5                     # three photos, two clips
    assert leftovers.main([]) == 1                 # same database as main
    out = capsys.readouterr().out
    assert f"record {rid}:" in out and "connect_messages.sender_email" in out
    assert email.lower() not in out.lower()
    with main.SessionLocal() as db:                # and it changed nothing
        assert _left_at(db, email) == _all_columns()


def test_the_check_is_clean_after_an_erase(monkeypatch):
    email = _email("clean").title()
    with main.SessionLocal() as db:
        _account(db, email)
        rid = _delete(db, email)
        _rows_at(db, email)
    _at(LATE, monkeypatch)
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
        assert _record(db, rid)[1]
    assert _found(rid) == (None, False, False)


def test_the_check_does_not_judge_an_address_in_use_again():
    """The rows under it may be the new account's own."""
    email = _email("again")
    with main.SessionLocal() as db:
        rid = _erased_before_the_fix(db, email)
        _account(db, email.title())
        _rows_at(db, email)
    assert _found(rid) == (None, True, False)


def test_the_check_names_an_erase_that_never_happened():
    """What the collision between two reporters left: past its date, not erased.
    One that is only just due is the next sweep's."""
    now = datetime.now(timezone.utc)
    with main.SessionLocal() as db:
        late, due, open_ = (_email(t) for t in ("late", "due", "open"))
        ids = []
        for email, until in ((late, now - timedelta(days=9)),
                             (due, now - timedelta(hours=2)),
                             (open_, now + timedelta(days=9))):
            _account(db, email)
            ids.append(_delete(db, email, restore_until=until))
    assert [_found(i)[2] for i in ids] == [True, False, False]


def test_the_check_looks_everywhere_an_address_is_kept():
    """A new address column has to be added to the check, or be staff's."""
    staff = {"assignee_email", "assigned_to"}
    expected = {(m.__tablename__, c) for m, c, kind in main.ACCOUNT_EMAIL_COLUMNS
                if kind in ("OWNED", "MOVED") and c not in staff}
    assert set(leftovers.ADDRESSES) == expected | {("deletion_requests", "email")}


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
