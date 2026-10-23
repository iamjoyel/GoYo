"""Registering a phone's Nearby keys, and the certificate that comes back.

The order of what can go wrong, most damaging first:

1. **Someone registers keys they do not hold.** Both proofs must pass, over a
   nonce that was issued to THIS account, once, in the last ten minutes. A
   nonce is spent on first use even when the proof then fails, so a captured
   one cannot be retried.
2. **A blocked or restricted person mints identities.** At most three new
   keys a week; a fourth active key retires the oldest; a restricted account
   gets no certificate at all, and that is what makes a restriction reach
   phones that never go online.
3. **The certificate says too much.** It is checked against the dev CA here
   and carries only the two keys and two times (test_nearby_certs.py).
4. **No CA configured.** Issue answers 503 and nothing else changes.
"""
import base64
from datetime import datetime, timedelta

import pytest

from test_support_nearby import keyring, use_scratch_db

_DB = use_scratch_db(__file__)

import main  # noqa: E402
import nearby_ca  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from test_support_nearby import (add_action, drop_scratch_db,  # noqa: E402
                                 ensure_ca, headers, pop_body,
                                 register, user)

client = TestClient(main.app)
keys = keyring(__name__)


def setup_module(module):
    ensure_ca()


def teardown_module(module):
    drop_scratch_db(_DB)


def _verify(cert_b64):
    ca = ensure_ca()
    return nearby_ca.verify_certificate(base64.b64decode(cert_b64),
                                        {ca.key_id: ca.public_key},
                                        now_s=int(datetime.now().timestamp()))


def _challenge(email):
    r = client.post("/api/nearby/device-keys/challenge", headers=headers(email))
    assert r.status_code == 200, r.text
    return r.json()


def _keys_of(email):
    db = main.SessionLocal()
    try:
        return (db.query(main.NearbyDeviceKey)
                  .filter(main.NearbyDeviceKey.user_email == email)
                  .order_by(main.NearbyDeviceKey.id).all())
    finally:
        db.close()


def test_registering_returns_a_certificate_over_exactly_those_keys():
    user("reg_ok@goyo.test")
    k = keys(10)
    r = register(client, "reg_ok@goyo.test", k)
    assert r.status_code == 200, r.text
    body = r.json()
    info = _verify(body["certificate"])
    assert (info.ed_pub, info.x_pub) == (k.ed_pub, k.x_pub)
    assert body["key_id"] == _keys_of("reg_ok@goyo.test")[0].id
    assert "@" not in r.text.replace("reg_ok@goyo.test", "")  # no other email
    # The audit names the account and a key prefix, never the whole key.
    db = main.SessionLocal()
    try:
        row = (db.query(main.AuditLog)
                 .filter(main.AuditLog.action == "nearby_key_register",
                         main.AuditLog.target == "reg_ok@goyo.test").first())
        assert row is not None and row.detail == k.ed_hex[:8]
    finally:
        db.close()


def test_no_token_no_challenge():
    assert client.post("/api/nearby/device-keys/challenge").status_code == 401


def test_a_nonce_works_once():
    user("reg_once@goyo.test")
    k = keys(11)
    ch = _challenge("reg_once@goyo.test")
    body = pop_body(k, ch["nonce"], ch["pop_pub"])
    first = client.post("/api/nearby/device-keys", json=body,
                        headers=headers("reg_once@goyo.test"))
    assert first.status_code == 200
    again = client.post("/api/nearby/device-keys", json=body,
                        headers=headers("reg_once@goyo.test"))
    assert again.status_code == 400


def test_a_failed_proof_still_spends_the_nonce():
    user("reg_spent@goyo.test")
    k = keys(12)
    ch = _challenge("reg_spent@goyo.test")
    body = pop_body(k, ch["nonce"], ch["pop_pub"])
    bad = dict(body, x_mac=base64.b64encode(b"\x00" * 32).decode())
    assert client.post("/api/nearby/device-keys", json=bad,
                       headers=headers("reg_spent@goyo.test")).status_code == 400
    assert client.post("/api/nearby/device-keys", json=body,
                       headers=headers("reg_spent@goyo.test")).status_code == 400


def test_another_accounts_nonce_is_refused():
    user("reg_alice@goyo.test")
    user("reg_mallory@goyo.test")
    k = keys(13)
    ch = _challenge("reg_alice@goyo.test")
    body = pop_body(k, ch["nonce"], ch["pop_pub"])
    r = client.post("/api/nearby/device-keys", json=body,
                    headers=headers("reg_mallory@goyo.test"))
    assert r.status_code == 400


def test_an_expired_nonce_is_refused():
    user("reg_late@goyo.test")
    ch = _challenge("reg_late@goyo.test")
    db = main.SessionLocal()
    try:
        row = db.query(main.NearbyKeyChallenge).filter(
            main.NearbyKeyChallenge.nonce == ch["nonce"]).first()
        row.created_at = (datetime.now() - timedelta(minutes=11)).isoformat()
        db.commit()
    finally:
        db.close()
    body = pop_body(keys(14), ch["nonce"], ch["pop_pub"])
    assert client.post("/api/nearby/device-keys", json=body,
                       headers=headers("reg_late@goyo.test")).status_code == 400


@pytest.mark.parametrize("field,value", [
    ("ed_sig", base64.b64encode(b"\x00" * 64).decode()),
    ("ed_pub", "ab" * 32),
    ("ed_pub", "not-hex"),
    ("x_pub", "AB" * 32),            # upper-case hex is not the canonical form
    ("nonce", "%%%"),
])
def test_bad_proofs_and_malformed_fields_are_refused(field, value):
    user("reg_bad@goyo.test")
    ch = _challenge("reg_bad@goyo.test")
    body = dict(pop_body(keys(15), ch["nonce"], ch["pop_pub"]), **{field: value})
    r = client.post("/api/nearby/device-keys", json=body,
                    headers=headers("reg_bad@goyo.test"))
    assert r.status_code in (400, 422), r.text


def test_someone_elses_registered_key_is_a_conflict():
    user("reg_first@goyo.test")
    user("reg_second@goyo.test")
    k = keys(16)
    assert register(client, "reg_first@goyo.test", k).status_code == 200
    # The same private keys under another account (a phone that switched
    # accounts without making new keys): refused, so the app makes new ones.
    assert register(client, "reg_second@goyo.test", k).status_code == 409


def test_re_registering_your_own_key_is_idempotent():
    user("reg_again@goyo.test")
    k = keys(17)
    a = register(client, "reg_again@goyo.test", k)
    b = register(client, "reg_again@goyo.test", k)
    assert a.status_code == b.status_code == 200
    assert a.json()["key_id"] == b.json()["key_id"]
    assert len(_keys_of("reg_again@goyo.test")) == 1


def test_the_fourth_new_key_in_a_week_is_refused():
    user("reg_churn@goyo.test")
    for seed in (20, 21, 22):
        assert register(client, "reg_churn@goyo.test", keys(seed)).status_code == 200
    r = register(client, "reg_churn@goyo.test", keys(23))
    assert r.status_code == 429
    assert "another phone" in r.json()["detail"]


def test_a_fourth_active_key_retires_the_oldest():
    user("reg_rotate@goyo.test")
    for seed in (30, 31, 32):
        assert register(client, "reg_rotate@goyo.test", keys(seed)).status_code == 200
    # Age the three past the weekly window, then add a fourth.
    db = main.SessionLocal()
    try:
        for row in db.query(main.NearbyDeviceKey).filter(
                main.NearbyDeviceKey.user_email == "reg_rotate@goyo.test"):
            row.created_at = (datetime.now() - timedelta(days=8)).isoformat()
        db.commit()
    finally:
        db.close()
    assert register(client, "reg_rotate@goyo.test", keys(33)).status_code == 200
    rows = _keys_of("reg_rotate@goyo.test")
    active = [r for r in rows if r.revoked_at is None]
    assert len(active) == 3
    assert rows[0].revoked_at is not None
    assert rows[0].ed_pub == keys(30).ed_hex


def test_a_restricted_account_gets_no_certificate():
    user("reg_restricted@goyo.test")
    add_action("reg_restricted@goyo.test", "nearby_restricted")
    r = register(client, "reg_restricted@goyo.test", keys(40))
    assert r.status_code == 403
    assert r.json()["reason"] == "restricted"


def test_no_traveller_card_no_certificate():
    user("reg_nocard@goyo.test", profile=False)
    r = register(client, "reg_nocard@goyo.test", keys(41))
    assert r.status_code == 403
    assert r.json()["reason"] == "needs_card"


def test_no_ca_means_503_and_nothing_stored(monkeypatch):
    user("reg_noca@goyo.test")
    monkeypatch.setattr(main, "_ca", None)
    r = client.post("/api/nearby/device-keys/challenge",
                    headers=headers("reg_noca@goyo.test"))
    assert r.status_code == 503
    assert _keys_of("reg_noca@goyo.test") == []


def test_challenges_are_rate_limited():
    user("reg_spam@goyo.test")
    codes = [client.post("/api/nearby/device-keys/challenge",
                         headers=headers("reg_spam@goyo.test")).status_code
             for _ in range(11)]
    assert codes[:10] == [200] * 10
    assert codes[10] == 429


# ── Renewal and revoking ────────────────────────────────────────────────────

def test_renewal_returns_a_fresh_certificate():
    user("renew_ok@goyo.test")
    k = keys(50)
    key_id = register(client, "renew_ok@goyo.test", k).json()["key_id"]
    r = client.get(f"/api/nearby/certificate?key_id={key_id}",
                   headers=headers("renew_ok@goyo.test"))
    assert r.status_code == 200
    assert _verify(r.json()["certificate"]).ed_pub == k.ed_pub


def test_you_cannot_renew_someone_elses_key():
    user("renew_owner@goyo.test")
    user("renew_other@goyo.test")
    key_id = register(client, "renew_owner@goyo.test",
                      keys(51)).json()["key_id"]
    r = client.get(f"/api/nearby/certificate?key_id={key_id}",
                   headers=headers("renew_other@goyo.test"))
    assert r.status_code == 404


def test_a_restriction_stops_renewal():
    user("renew_restricted@goyo.test")
    key_id = register(client, "renew_restricted@goyo.test",
                      keys(52)).json()["key_id"]
    add_action("renew_restricted@goyo.test", "nearby_restricted")
    r = client.get(f"/api/nearby/certificate?key_id={key_id}",
                   headers=headers("renew_restricted@goyo.test"))
    assert r.status_code == 403
    assert r.json()["reason"] == "restricted"


def test_a_revoked_key_is_not_renewed_and_cannot_be_re_registered():
    user("revoke_me@goyo.test")
    k = keys(53)
    key_id = register(client, "revoke_me@goyo.test", k).json()["key_id"]
    d = client.delete(f"/api/nearby/device-keys/{key_id}",
                      headers=headers("revoke_me@goyo.test"))
    assert d.status_code == 200
    r = client.get(f"/api/nearby/certificate?key_id={key_id}",
                   headers=headers("revoke_me@goyo.test"))
    assert r.status_code == 403 and r.json()["reason"] == "revoked"
    assert register(client, "revoke_me@goyo.test", k).status_code == 409


def test_you_cannot_revoke_someone_elses_key():
    user("revoke_owner@goyo.test")
    user("revoke_other@goyo.test")
    key_id = register(client, "revoke_owner@goyo.test",
                      keys(54)).json()["key_id"]
    r = client.delete(f"/api/nearby/device-keys/{key_id}",
                      headers=headers("revoke_other@goyo.test"))
    assert r.status_code == 404
    assert _keys_of("revoke_owner@goyo.test")[0].revoked_at is None
