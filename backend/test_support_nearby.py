"""Shared set-up for the Secure Nearby test files. It holds no tests itself.

Named test_*.py only so .dockerignore keeps it out of the image (the Dockerfile
copies every *.py). Each test module calls `use_scratch_db(__file__)` BEFORE
importing main, the way every other backend test sets GOYO_DATABASE_URL first:
the database a module binds to is decided at import.
"""
import base64
import os
import sys
from typing import NamedTuple

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def use_scratch_db(test_file: str) -> str:
    name = "_" + os.path.splitext(os.path.basename(test_file))[0] + ".db"
    path = os.path.join(os.path.dirname(os.path.abspath(test_file)), name)
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(path + suffix)
        except (FileNotFoundError, PermissionError):
            pass
    os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{path}")
    os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
    os.environ.setdefault("GOYO_NEARBY_DEV_CA", "1")
    return path


def drop_scratch_db(path: str) -> None:
    import main
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(path + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def ensure_ca():
    """The dev CA, even when another module imported main without the flag.

    In a full-suite run the first module to import main decides its
    environment; CI sets GOYO_NEARBY_DEV_CA, a local run may not have.
    """
    import main
    import nearby_ca
    if main._ca is None:
        main._ca = nearby_ca.load_ca({"GOYO_NEARBY_DEV_CA": "1"})
    return main._ca


def user(email, name=None, *, role="User", status="Active", profile=True,
         shadowbanned=False):
    import main
    db = main.SessionLocal()
    try:
        u = db.query(main.User).filter(main.User.email == email).first()
        if u is None:
            u = main.User(user_name=name or email.split("@")[0], email=email,
                          password="x", role=role, status=status,
                          joined="2026-01-01")
            db.add(u)
            db.commit()
            db.refresh(u)
        if profile and not db.query(main.ConnectProfile).filter(
                main.ConnectProfile.user_email == email).first():
            db.add(main.ConnectProfile(
                user_email=email, display_name=name or email.split("@")[0],
                age=30, gender="other", home_lat=1, home_lon=1,
                discoverable=True, shadowbanned=shadowbanned, user_id=u.id,
                created_at=main._now_str()))
            db.commit()
        return u.id
    finally:
        db.close()


def headers(email):
    import main
    return {"Authorization": f"Bearer {main.create_session_token(email, amr='otp')}"}


def admin_headers(email="safety_admin@goyo.test"):
    user(email, email.split("@")[0], role="Admin", profile=False)
    return headers(email)


class Keys(NamedTuple):
    ed_priv: object
    x_priv: object
    ed_pub: bytes
    x_pub: bytes

    @property
    def ed_hex(self):
        return self.ed_pub.hex()

    @property
    def x_hex(self):
        return self.x_pub.hex()


def _keys(label: str) -> Keys:
    import hashlib
    from cryptography.hazmat.primitives.asymmetric.ed25519 import (
        Ed25519PrivateKey)
    from cryptography.hazmat.primitives.asymmetric.x25519 import (
        X25519PrivateKey)
    from cryptography.hazmat.primitives.serialization import (
        Encoding, PublicFormat)
    raw = (Encoding.Raw, PublicFormat.Raw)
    ed = Ed25519PrivateKey.from_private_bytes(
        hashlib.sha256(f"ed:{label}".encode()).digest())
    x = X25519PrivateKey.from_private_bytes(
        hashlib.sha256(f"x:{label}".encode()).digest())
    return Keys(ed, x, ed.public_key().public_bytes(*raw),
                x.public_key().public_bytes(*raw))


def keyring(namespace: str):
    """`keys(n)` for one test file: the same n always gives the same keys
    there, and never another file's -- CI runs every file against one shared
    database, where two files registering one key would collide."""
    return lambda seed: _keys(f"{namespace}:{seed}")


def b64(raw: bytes) -> str:
    return base64.b64encode(raw).decode("ascii")


def pop_body(k: Keys, nonce_b64: str, pop_pub_b64: str, platform="android"):
    """The registration body the phone sends: both proofs over the nonce."""
    from cryptography.hazmat.primitives import hashes, hmac
    from cryptography.hazmat.primitives.asymmetric.x25519 import (
        X25519PublicKey)
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    import nearby_ca
    nonce = base64.b64decode(nonce_b64)
    transcript = nearby_ca.pop_transcript(k.ed_pub, k.x_pub, nonce)
    shared = k.x_priv.exchange(
        X25519PublicKey.from_public_bytes(base64.b64decode(pop_pub_b64)))
    mac_key = HKDF(algorithm=hashes.SHA256(), length=32, salt=nonce,
                   info=b"GoYoPoP/2 x").derive(shared)
    mac = hmac.HMAC(mac_key, hashes.SHA256())
    mac.update(transcript)
    return {"ed_pub": k.ed_hex, "x_pub": k.x_hex, "platform": platform,
            "nonce": nonce_b64, "ed_sig": b64(k.ed_priv.sign(transcript)),
            "x_mac": b64(mac.finalize())}


def register(client, email, k: Keys, platform="android"):
    """Challenge, then register; returns the registration response."""
    ch = client.post("/api/nearby/device-keys/challenge",
                     headers=headers(email))
    assert ch.status_code == 200, ch.text
    body = pop_body(k, ch.json()["nonce"], ch.json()["pop_pub"], platform)
    return client.post("/api/nearby/device-keys", json=body,
                       headers=headers(email))


def match(a, b) -> int:
    import main
    db = main.SessionLocal()
    try:
        lo, hi = sorted([a, b])
        m = db.query(main.ConnectMatch).filter(
            main.ConnectMatch.user_a == lo,
            main.ConnectMatch.user_b == hi).first()
        if m is None:
            m = main.ConnectMatch(user_a=lo, user_b=hi,
                                  created_at=main._now_str())
            db.add(m)
            db.commit()
            db.refresh(m)
        return m.id
    finally:
        db.close()


def envelope(sender: Keys, *, recipient: bytes = None, text="hi", kind=1,
             msg_id: bytes = b"\x01" * 16, sent_at_ms=1_800_000_000_000,
             request_hash: bytes = None) -> str:
    """A signed envelope as the app sends it, base64."""
    from nearby_ca import tlv, u8, u64
    domain = b"GoYoReq/2" if request_hash is not None else b"GoYoMsg/2"
    fields = [(0x00, domain), (0x01, u8(1)), (0x02, u8(kind)),
              (0x03, msg_id), (0x04, u64(sent_at_ms)),
              (0x05, sender.ed_pub)]
    if request_hash is None:
        fields.append((0x06, recipient))
    else:
        fields.append((0x07, request_hash))
    if text is not None:
        fields.append((0x08, text.encode("utf-8")))
    body = tlv(fields)
    return b64(tlv([(0x01, body), (0x02, sender.ed_priv.sign(body))]))


def add_action(subject, kind, *, expires_at=None, revoked=False,
               created_at=None):
    import main
    from datetime import datetime
    db = main.SessionLocal()
    try:
        a = main.ModerationAction(
            subject_email=subject, kind=kind, category="harassment",
            reason="Repeated unwanted messages", actor="t@goyo.test",
            created_at=created_at or datetime.now().isoformat(),
            expires_at=expires_at,
            revoked_at=datetime.now().isoformat() if revoked else None)
        db.add(a)
        db.commit()
        db.refresh(a)
        return a.id
    finally:
        db.close()
