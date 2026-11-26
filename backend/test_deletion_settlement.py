"""Account deletion settles only coins whose seals verify.

Soft deletion used to read the wallet's balance and paid levels without
checking its seal, empty it into the global vault, and record both figures
for a restore. Erasure checked the seal; deletion did not. So a wallet edited
directly in the database raised the vault by whatever the edit said, and a
restore inside the 30 days paid the edited figure back out under a fresh,
valid seal: deleting and restoring laundered the tampering. A vault whose own
seal was broken lost the coins instead (_deposit_into refuses it, but the
wallet was emptied and the figure recorded all the same).

What must hold now:
  * a deletion always revokes access and opens the usual lifecycle, whatever
    the seals say -- the privacy deletion never waits on a coin check;
  * coins move, and become restorable, only when wallet and vault both verify
    under the lock; otherwise the settlement is HELD: nothing moves, the
    wallet row is left exactly as it was, and the record keeps the figures it
    read, unverified, for reconciliation;
  * a restore never reseals a wallet whose seal fails, and pays nothing for a
    held record; the erasure deposits nothing for one;
  * every step is idempotent: a failed deletion leaves nothing behind, and a
    retry, a second delete or a second restore settles at most once.
"""
import os
import sys
import uuid
from datetime import datetime, timedelta, timezone

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_deletion_settlement.db")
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

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402

# Far enough out that nothing another test file leaves behind is due when the
# clock is stood past it -- only the records these tests make move.
DEADLINE = datetime(2031, 3, 1, 12, 0, 0, tzinfo=timezone.utc)
INSIDE = DEADLINE - timedelta(days=1)
LATE = DEADLINE + timedelta(days=1)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _quiet(monkeypatch):
    # main's maintenance thread, started at import, would run the sweep under
    # this file's frozen clock.
    monkeypatch.setattr(main, "run_scheduled_maintenance",
                        lambda force=False: {})
    main._TOKEN_VERSIONS.clear()
    yield
    main._TOKEN_VERSIONS.clear()


def _email(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@settlement.test"


def _at(moment, monkeypatch):
    monkeypatch.setattr(main, "_utcnow", lambda: moment)


def _account(db, email, *, coins=0, levels=0):
    """An account whose wallet holds `coins` paid from the vault, with
    `levels` recorded as paid, all under a valid seal."""
    user = main.User(user_name="u_" + uuid.uuid4().hex[:10], email=email,
                     password="unused", role="User", status="Active",
                     joined="Oct 01, 2026")
    db.add(user)
    db.commit()
    main._get_coin_row(db, email)
    if coins:
        while (main._get_vault(db).coins or 0) < coins:
            main._mint_signup_coins(db)
        assert main._credit_wallet_from_vault(db, email, coins)
    if levels:
        row = db.query(main.UserCoin).filter(
            main.UserCoin.user_id == user.id).one()
        row.paid_levels = levels
        main._seal_coin_row(row)
        db.commit()
    return user.id


def _user(db, uid):
    db.expire_all()
    return db.query(main.User).filter(main.User.id == uid).first()


def _wallet(db, uid):
    """The wallet row exactly as stored: figures AND seal, so a reseal shows."""
    db.expire_all()
    w = db.query(main.UserCoin).filter(main.UserCoin.user_id == uid).first()
    if w is None:
        return None
    return (w.coins, w.paid_levels, w.awaiting_coins, w.salt, w.signature,
            main._coin_row_verified(w))


def _tamper_wallet(db, uid, coins):
    """A direct database edit: the balance changes, the seal does not."""
    db.query(main.UserCoin).filter(main.UserCoin.user_id == uid).update(
        {"coins": coins})
    db.commit()


def _vault(db):
    db.expire_all()
    v = main._get_vault(db)
    return v.coins, v.total_minted, main._vault_verified(v)


def _ledger(db):
    """(total_minted, vault + every VERIFIED wallet): the coin invariant over
    what can be vouched for. A tampered wallet's figure is not money."""
    db.expire_all()
    v = main._get_vault(db)
    verified = sum(w.coins or 0 for w in db.query(main.UserCoin).all()
                   if main._coin_row_verified(w))
    return v.total_minted, (v.coins or 0) + verified


def _delete(db, uid, *, restore_until=DEADLINE):
    """Delete the account the real way; return its record's id."""
    main._soft_delete_account(db, _user(db, uid))
    rec = (db.query(main.DeletedAccount)
           .filter(main.DeletedAccount.user_id == uid)
           .order_by(main.DeletedAccount.id.desc()).first())
    rec.restore_until = restore_until.isoformat()
    db.commit()
    return rec.id


def _record(db, rid):
    db.expire_all()
    return db.query(main.DeletedAccount).filter(
        main.DeletedAccount.id == rid).one()


def _records(db, uid):
    db.expire_all()
    return db.query(main.DeletedAccount).filter(
        main.DeletedAccount.user_id == uid).count()


def _restore(db, uid, rid):
    rec = _record(db, rid)
    return main._restore_account(db, _user(db, uid), rec)


def _erase(db, uid, rid):
    rec = main._lock_deletion_record(db, rid, uid)
    return main._erase_deleted_account(db, rec, uid, via="sweep")


def _audits(action, target):
    with main.SessionLocal() as db:
        return db.query(main.AuditLog).filter(
            main.AuditLog.action == action,
            main.AuditLog.target == target).all()


def _token_version(db, uid):
    return _user(db, uid).token_version or 0


# ── Verified wallets: deletion and restoration settle exactly once ───────────

def test_a_verified_wallet_goes_to_the_vault_and_comes_back(monkeypatch):
    email = _email("valid")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=35, levels=7)
        vault_before, minted, _ = _vault(db)
        ledger = _ledger(db)
        versions = _token_version(db, uid)

        rid = _delete(db, uid)
        rec = _record(db, rid)
        assert (rec.coins_at_deletion, rec.paid_levels_at_deletion) == (35, 7)
        assert rec.settlement_held_reason is None
        assert rec.held_coins is None and rec.held_paid_levels is None
        assert _vault(db) == (vault_before + 35, minted, True)
        wallet = _wallet(db, uid)
        assert wallet[0] == 0 and wallet[5] is True
        assert _ledger(db) == ledger
        assert _user(db, uid).status == "Deleted"
        assert _token_version(db, uid) == versions + 1

        _at(INSIDE, monkeypatch)
        assert _restore(db, uid, rid) is True
        assert _user(db, uid).status == "Active"
        wallet = _wallet(db, uid)
        assert (wallet[0], wallet[1], wallet[5]) == (35, 7, True)
        assert _vault(db) == (vault_before, minted, True)
        assert _ledger(db) == ledger

        # A second restore finds the record restored and pays nothing again.
        assert _restore(db, uid, rid) is False
        assert _wallet(db, uid)[0] == 35
        assert _vault(db) == (vault_before, minted, True)


def test_a_restore_keeps_coins_credited_after_the_deletion(monkeypatch):
    """A referral can settle into a deleted referrer's wallet. The restore
    used to SET the balance to the recorded figure, and those coins left the
    vault for a wallet that then forgot them."""
    email = _email("credited")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=30)
        rid = _delete(db, uid)
        while (main._get_vault(db).coins or 0) < 20:
            main._mint_signup_coins(db)
        assert main._credit_wallet_from_vault(db, email, 20)
        ledger = _ledger(db)

        _at(INSIDE, monkeypatch)
        assert _restore(db, uid, rid) is True
        wallet = _wallet(db, uid)
        assert (wallet[0], wallet[5]) == (50, True)
        assert _ledger(db) == ledger


def test_a_second_delete_settles_nothing_more():
    email = _email("twice")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=20)
        ledger = _ledger(db)
        _delete(db, uid)
        after_first = (_vault(db), _wallet(db, uid))
        main._soft_delete_account(db, _user(db, uid))
        assert (_vault(db), _wallet(db, uid)) == after_first
        assert _records(db, uid) == 1
        assert _ledger(db) == ledger


def test_a_failed_deletion_leaves_nothing_and_the_retry_settles_once(
        monkeypatch):
    email = _email("retry")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=25)
        vault_before, minted, _ = _vault(db)
        wallet_before = _wallet(db, uid)
        ledger = _ledger(db)
        versions = _token_version(db, uid)

        real_bump = main._bump_token_version

        def crash(db_, user_):
            real_bump(db_, user_)
            raise RuntimeError("database went away")

        monkeypatch.setattr(main, "_bump_token_version", crash)
        with pytest.raises(RuntimeError):
            main._soft_delete_account(db, _user(db, uid))
        db.rollback()      # what get_db's session close does to a failed request
        assert _user(db, uid).status == "Active"
        assert _wallet(db, uid) == wallet_before
        assert _vault(db) == (vault_before, minted, True)
        assert _records(db, uid) == 0
        assert _token_version(db, uid) == versions

        monkeypatch.setattr(main, "_bump_token_version", real_bump)
        rid = _delete(db, uid)
        assert _records(db, uid) == 1
        assert _record(db, rid).coins_at_deletion == 25
        assert _vault(db) == (vault_before + 25, minted, True)
        assert _ledger(db) == ledger


# ── A broken wallet seal: delete the account, hold the coins ─────────────────

def test_a_tampered_wallet_is_deleted_but_never_settled():
    email = _email("tampered")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=10, levels=2)
        _tamper_wallet(db, uid, 5000)
        tampered = _wallet(db, uid)
        assert tampered[5] is False
        vault_before = _vault(db)
        ledger = _ledger(db)
        versions = _token_version(db, uid)

        rid = _delete(db, uid)

        # The privacy deletion went ahead: access revoked, lifecycle open.
        assert _user(db, uid).status == "Deleted"
        assert _token_version(db, uid) == versions + 1
        rec = _record(db, rid)
        assert rec.restore_until and rec.ledger_expires_at
        assert not rec.held_reason          # erasure is NOT held
        # Not one coin moved, and the evidence is untouched.
        assert _vault(db) == vault_before
        assert _wallet(db, uid) == tampered
        assert _ledger(db) == ledger
        # Nothing unverified is restorable; what was read is kept to reconcile.
        assert (rec.coins_at_deletion, rec.paid_levels_at_deletion) == (0, 0)
        assert "wallet" in rec.settlement_held_reason
        assert (rec.held_coins, rec.held_paid_levels) == (5000, 2)
        held = _audits("account_settlement_held", email)
        assert len(held) == 1 and held[0].severity == "critical"


def test_restoring_a_held_record_pays_nothing_and_reseals_nothing(
        monkeypatch):
    email = _email("held-restore")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=10, levels=2)
        _tamper_wallet(db, uid, 5000)
        tampered = _wallet(db, uid)
        rid = _delete(db, uid)
        vault_before = _vault(db)

        _at(INSIDE, monkeypatch)
        assert _restore(db, uid, rid) is True
        assert _user(db, uid).status == "Active"
        assert _wallet(db, uid) == tampered     # still frozen as tampered
        assert _vault(db) == vault_before
        rec = _record(db, rid)
        assert rec.restored and rec.settlement_held_reason


def test_erasing_a_held_record_deposits_nothing(monkeypatch):
    email = _email("held-erase")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=10)
        _tamper_wallet(db, uid, 5000)
        rid = _delete(db, uid)
        vault_before = _vault(db)

        _at(LATE, monkeypatch)
        assert _erase(db, uid, rid) is not None
        assert _user(db, uid) is None            # the personal data is gone
        assert _wallet(db, uid) is None
        assert _vault(db) == vault_before
        rec = _record(db, rid)
        assert rec.purged_at and rec.settlement_held_reason
        assert rec.held_coins == 5000            # still there to reconcile
        # A second erase finds nothing left to do and moves nothing.
        assert main._lock_deletion_record(db, rid, uid).purged_at
        db.commit()
        assert _vault(db) == vault_before


def test_a_broken_vault_seal_holds_the_settlement_and_the_wallet_keeps_its_coins(
        monkeypatch):
    email = _email("vault")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=15, levels=3)
    with main.SessionLocal() as db:
        wallet = _wallet(db, uid)
    assert wallet[5] is True

    # Broken only for the deletion: the vault is mended before the restore.
    with main.SessionLocal() as db:
        v = main._get_vault(db)
        saved = (v.salt, v.signature)
        v.signature = "0" * 64
        db.commit()
        vault_before = _vault(db)
        try:
            rid = _delete(db, uid)
        finally:
            v = main._get_vault(db)
            v.salt, v.signature = saved
            db.commit()
        assert _vault(db)[:2] == vault_before[:2]
        assert _wallet(db, uid) == wallet        # neither emptied nor resealed
        rec = _record(db, rid)
        assert (rec.coins_at_deletion, rec.paid_levels_at_deletion) == (0, 0)
        assert "vault" in rec.settlement_held_reason
        assert (rec.held_coins, rec.held_paid_levels) == (15, 3)
        assert _user(db, uid).status == "Deleted"

        _at(INSIDE, monkeypatch)
        ledger = _ledger(db)
        assert _restore(db, uid, rid) is True
        assert _wallet(db, uid) == wallet        # its own coins, as they were
        assert _ledger(db) == ledger


def test_a_wallet_tampered_after_deletion_is_not_resealed_by_restore(
        monkeypatch):
    email = _email("late-tamper")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=40)
        rid = _delete(db, uid)
        _tamper_wallet(db, uid, 900)
        tampered = _wallet(db, uid)
        vault_before = _vault(db)

        _at(INSIDE, monkeypatch)
        assert _restore(db, uid, rid) is True
        assert _user(db, uid).status == "Active"
        assert _wallet(db, uid) == tampered      # no fresh seal over the edit
        assert _vault(db) == vault_before        # the 40 stay in the vault
        rec = _record(db, rid)
        assert rec.restored and "wallet" in rec.settlement_held_reason
        assert rec.held_coins == 900
        assert len(_audits("account_settlement_held", email)) == 1


class _BrokenVault:
    """The vault's seal broken inside the block, the exact row back after."""

    def __enter__(self):
        with main.SessionLocal() as db:
            v = main._get_vault(db)
            self.saved = (v.salt, v.signature)
            v.signature = "0" * 64
            db.commit()

    def __exit__(self, *exc):
        with main.SessionLocal() as db:
            v = main._get_vault(db)
            v.salt, v.signature = self.saved
            db.commit()
            assert main._vault_verified(v)


def _vault_held_deletion(db, email, *, coins=15, levels=3, awaiting=False):
    uid = _account(db, email, coins=coins, levels=levels)
    if awaiting:
        # Not covered by the seal: a payout pending when the account went.
        db.query(main.UserCoin).filter(main.UserCoin.user_id == uid).update(
            {"awaiting_coins": True})
        db.commit()
    with _BrokenVault():
        rid = _delete(db, uid)
    assert "vault" in _record(db, rid).settlement_held_reason
    return uid, rid


def test_a_mint_never_pays_a_deleted_wallet_held_with_a_payout_pending():
    email = _email("pending")
    with main.SessionLocal() as db:
        uid, _rid = _vault_held_deletion(db, email, awaiting=True)
        wallet = _wallet(db, uid)
        assert wallet[2] is True
        main._mint_signup_coins(db)          # runs _fulfil_pending
        assert _wallet(db, uid) == wallet


def test_a_vault_held_wallet_is_settled_at_erasure_once_both_seals_verify(
        monkeypatch):
    email = _email("mended")
    with main.SessionLocal() as db:
        uid, rid = _vault_held_deletion(db, email, coins=15)
        vault_before, minted, _ = _vault(db)
        ledger = _ledger(db)

        _at(LATE, monkeypatch)
        assert _erase(db, uid, rid) is not None
        assert _wallet(db, uid) is None
        # The 15 genuine coins went back to the vault, not out of the ledger.
        assert _vault(db) == (vault_before + 15, minted, True)
        assert _ledger(db) == ledger
        assert len(_audits("account_settlement_released", email)) == 1


def test_a_wallet_tampered_after_deletion_is_held_at_erasure(monkeypatch):
    """An emptied wallet whose paid_levels were edited: no coins to move, but
    the seal fails, so the record keeps the figures the purge deletes."""
    email = _email("erase-tamper")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=12, levels=2)
        rid = _delete(db, uid)
        db.query(main.UserCoin).filter(main.UserCoin.user_id == uid).update(
            {"paid_levels": 40})
        db.commit()
        vault_before = _vault(db)

        _at(LATE, monkeypatch)
        assert _erase(db, uid, rid) is not None
        assert _vault(db) == vault_before
        rec = _record(db, rid)
        assert "wallet" in rec.settlement_held_reason
        assert (rec.held_coins, rec.held_paid_levels) == (0, 40)
        assert rec.coins_at_deletion == 12       # what the vault took, verified
        assert len(_audits("account_settlement_held", email)) == 1


def test_a_vault_broken_at_restore_holds_and_reseals_nothing(monkeypatch):
    email = _email("restore-vault")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=18)
        rid = _delete(db, uid)
        wallet = _wallet(db, uid)
        _at(INSIDE, monkeypatch)
        with _BrokenVault():
            vault_before = _vault(db)[:2]
            assert _restore(db, uid, rid) is True
            assert _vault(db)[:2] == vault_before
        assert _user(db, uid).status == "Active"
        assert _wallet(db, uid) == wallet        # not written, not resealed
        rec = _record(db, rid)
        assert rec.restored and "vault" in rec.settlement_held_reason
        assert rec.coins_at_deletion == 18       # still owed by the vault
        assert len(_audits("account_settlement_held", email)) == 1


def test_retiring_a_held_ledger_clears_its_coin_figures(monkeypatch):
    email = _email("retire")
    with main.SessionLocal() as db:
        uid = _account(db, email, coins=10)
        _tamper_wallet(db, uid, 5000)
        rid = _delete(db, uid)
        # Erasure still owed when the ledger runs out: the record is retired.
        db.query(main.DeletedAccount).filter(
            main.DeletedAccount.id == rid).update(
                {"held_reason": "test hold",
                 "ledger_expires_at": INSIDE.isoformat()})
        db.commit()
        _at(LATE, monkeypatch)
        assert main._expire_ledger(db, rid) == "retired"
        rec = _record(db, rid)
        assert rec.held_coins == 0 and rec.held_paid_levels == 0
        assert rec.settlement_held_reason        # why stays on the record
