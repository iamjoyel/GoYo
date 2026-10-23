"""The certificate authority for Offline Nearby device keys.

A phone running Nearby holds two keys: an Ed25519 identity key, which signs
every message, and an X25519 static key, which the Noise handshake uses. When
the phone is online it registers both against its GoYo account, and this
module signs a short-lived certificate over them. Peers check that certificate
over Bluetooth, with no server in the loop, against the CA public key pinned in
the app.

Why a certificate at all
------------------------
Offline, anyone can make a key. A certificate says "this key belongs to a GoYo
account in good standing", and nothing more: it carries the two keys, two
times and a flags field, and **no account id or email**. Anyone in Bluetooth
range sees it, so a name inside it would link a stranger to an account.

It expires after CERT_DAYS. That is the only way a restriction issued on the
server can reach phones that never go online: a restricted account stops
getting new certificates, and its old one lapses on everyone's phone.

Why TLV, not JSON
-----------------
The bytes are signed, so both ends must agree on them exactly. JSON lets the
same object be written several ways (key order, whitespace, escapes) and its
parsers disagree at the edges. Each TLV field is `tag u8 ‖ len u16 ‖ value`,
tags strictly ascending, so there is one encoding of any value and a parser
that is short enough to check by eye.

Why two proofs to register
--------------------------
The Ed25519 signature proves the phone holds the identity key. It proves
nothing about the X25519 key it names: anyone can sign over a victim's public
X25519 key and squat it, which would misroute reports and blocks. So the
phone also MACs the same transcript under X25519(x_priv, pop_pub), which only
the holder of x_priv can compute.

Pure on purpose: no FastAPI, SQLAlchemy or Pydantic. main.py stores keys and
calls in; everything here is testable without booting the app.
"""

from __future__ import annotations

import base64
import hmac as _hmac
import os
import struct
from dataclasses import dataclass
from typing import Optional

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, hmac
from cryptography.hazmat.primitives.asymmetric.ed25519 import (
    Ed25519PrivateKey, Ed25519PublicKey)
from cryptography.hazmat.primitives.asymmetric.x25519 import (
    X25519PrivateKey, X25519PublicKey)
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

MAX_TLV = 4096
KEY_LEN = 32
SIG_LEN = 64
NONCE_LEN = 32
VERSION = 1
CERT_DAYS = 14
# A phone's clock can be a day out (a dead battery, a manual timezone), and a
# certificate it wrongly thinks expired just shows the peer as "not verified".
CLOCK_GRACE_S = 86400

DOMAIN_CERT = b"GoYoCert/2"
DOMAIN_POP = b"GoYoPoP/2"
_POP_INFO = b"GoYoPoP/2 x"

# Public by design: a development CA anyone can reproduce, so tests and
# dev_sqlite.py can issue certificates. The app never pins it in a release.
_DEV_CA_SEED = b"goyo-dev-nearby-ca-seed-32-bytes"
_DEV_POP_SEED = b"goyo-dev-nearby-pop-seed-32bytes"

_RAW = (Encoding.Raw, PublicFormat.Raw)

_P = 2 ** 255 - 19
# The y-coordinates of Ed25519's small-order points: libsodium's
# ge25519_has_small_order blocklist, which compares with the sign bit
# cleared. The two order-8 values sum to p, which is how they were checked.
# OpenSSL (and so Python's cryptography) ACCEPTS these as public keys, and a
# signature `pub ‖ 0^32` then verifies for a large share of messages under
# them -- anyone could forge "that key's" messages, evidence and consents.
# The phone signs and verifies with libsodium, which refuses them; the server
# must refuse them too, or the two would disagree about what is genuine.
_ED_SMALL_ORDER_Y = frozenset({
    0, 1, _P - 1,
    int.from_bytes(bytes.fromhex(
        "26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05"),
        "little"),
    int.from_bytes(bytes.fromhex(
        "c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a"),
        "little"),
})


def ed25519_key_ok(pub: bytes) -> bool:
    """A canonical Ed25519 public key that is not a small-order point."""
    if len(pub) != KEY_LEN:
        return False
    y = int.from_bytes(pub, "little") & ((1 << 255) - 1)
    return y < _P and y not in _ED_SMALL_ORDER_Y


def x25519_key_ok(pub: bytes) -> bool:
    """A canonical X25519 public key: top bit clear and below p.

    Without this, one key has several byte strings (bit 255 is ignored by
    the curve, and u >= p wraps), so one phone could register the same static
    key to two accounts past the UNIQUE(x_pub) column. Small-order points are
    caught where they matter, by the all-zero check in the exchange.
    """
    return (len(pub) == KEY_LEN and not pub[31] & 0x80
            and int.from_bytes(pub, "little") < _P)


class TlvError(ValueError):
    """Bytes that are not exactly one well-formed TLV structure."""


class CertError(ValueError):
    """A certificate that must not be trusted, for whatever reason."""


# ── TLV ─────────────────────────────────────────────────────────────────────

def tlv(fields: list[tuple[int, bytes]]) -> bytes:
    """Encode fields, which must already be in strictly ascending tag order."""
    out = bytearray()
    last = -1
    for tag, value in fields:
        if not 0 <= tag <= 0xFF or tag <= last:
            raise ValueError(f"tag {tag:#x} is out of order")
        if len(value) > 0xFFFF:
            raise ValueError(f"tag {tag:#x} is too long")
        out += struct.pack(">BH", tag, len(value)) + value
        last = tag
    return bytes(out)


def parse_tlv(buf: bytes, required: set[int],
              optional: frozenset[int] | set[int] = frozenset(),
              max_len: int = MAX_TLV) -> dict[int, bytes]:
    """Decode `buf`, refusing anything that is not exactly well-formed.

    Rejected: a buffer over max_len, a header or value running past the end,
    a tag that does not ascend (so a duplicate too), a tag outside
    required|optional, and a required tag that is missing. Being strict here
    is the point -- every byte that reaches a signature check has one meaning.
    """
    if not buf or len(buf) > max_len:
        raise TlvError("empty or oversized")
    allowed = set(required) | set(optional)
    fields: dict[int, bytes] = {}
    i, last = 0, -1
    while i < len(buf):
        if len(buf) - i < 3:
            raise TlvError("truncated header")
        tag, length = struct.unpack_from(">BH", buf, i)
        i += 3
        if tag <= last:
            raise TlvError("tags out of order")
        if tag not in allowed:
            raise TlvError("unknown tag")
        if length > len(buf) - i:
            raise TlvError("value runs past the end")
        fields[tag] = bytes(buf[i:i + length])
        i += length
        last = tag
    if not set(required) <= fields.keys():
        raise TlvError("missing field")
    return fields


def u8(n: int) -> bytes:
    return struct.pack(">B", n)


def u16(n: int) -> bytes:
    return struct.pack(">H", n)


def u64(n: int) -> bytes:
    return struct.pack(">Q", n)


def _read(fmt: str, width: int, b: bytes) -> int:
    if len(b) != width:
        raise TlvError("integer of the wrong width")
    return struct.unpack(fmt, b)[0]


def read_u8(b: bytes) -> int:
    return _read(">B", 1, b)


def read_u16(b: bytes) -> int:
    return _read(">H", 2, b)


def read_u64(b: bytes) -> int:
    return _read(">Q", 8, b)


# ── Certificates ────────────────────────────────────────────────────────────

@dataclass(frozen=True)
class CertInfo:
    ca_key_id: int
    ed_pub: bytes
    x_pub: bytes
    issued_at: int
    expires_at: int
    flags: int


def pop_transcript(ed_pub: bytes, x_pub: bytes, nonce: bytes) -> bytes:
    """The bytes both proofs of possession cover."""
    return tlv([(0x00, DOMAIN_POP), (0x01, u8(VERSION)), (0x02, ed_pub),
                (0x03, x_pub), (0x04, nonce)])


def _pop_mac(shared: bytes, nonce: bytes, transcript: bytes) -> bytes:
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=nonce,
               info=_POP_INFO).derive(shared)
    mac = hmac.HMAC(key, hashes.SHA256())
    mac.update(transcript)
    return mac.finalize()


class CA:
    def __init__(self, ca_seed: bytes, pop_seed: bytes, key_id: int = 1):
        if len(ca_seed) != KEY_LEN or len(pop_seed) != KEY_LEN:
            raise ValueError("CA seeds must be 32 bytes")
        if not 0 <= key_id <= 0xFF:
            raise ValueError("CA key id must fit in one byte")
        self._signer = Ed25519PrivateKey.from_private_bytes(ca_seed)
        self._pop = X25519PrivateKey.from_private_bytes(pop_seed)
        self.key_id = key_id
        self.public_key = self._signer.public_key().public_bytes(*_RAW)
        self.pop_pub = self._pop.public_key().public_bytes(*_RAW)

    def issue(self, ed_pub: bytes, x_pub: bytes, now_s: int,
              days: int = CERT_DAYS, flags: int = 0) -> bytes:
        if not ed25519_key_ok(ed_pub) or not x25519_key_ok(x_pub):
            raise ValueError("keys must be canonical 32-byte public keys")
        body = tlv([(0x00, DOMAIN_CERT), (0x01, u8(VERSION)),
                    (0x02, u8(self.key_id)), (0x03, ed_pub), (0x04, x_pub),
                    (0x05, u64(now_s)), (0x06, u64(now_s + days * 86400)),
                    (0x07, u16(flags))])
        return tlv([(0x01, body), (0x02, self._signer.sign(body))])

    def verify_pop(self, ed_pub: bytes, x_pub: bytes, nonce: bytes,
                   ed_sig: bytes, x_mac: bytes) -> bool:
        """True only when the caller holds BOTH private keys."""
        if (not ed25519_key_ok(ed_pub) or not x25519_key_ok(x_pub)
                or len(nonce) != NONCE_LEN or len(ed_sig) != SIG_LEN):
            return False
        transcript = pop_transcript(ed_pub, x_pub, nonce)
        try:
            Ed25519PublicKey.from_public_bytes(ed_pub).verify(ed_sig,
                                                              transcript)
            # Raises ValueError when the result is all zero, i.e. x_pub is a
            # small-order point -- with which anyone could compute the MAC.
            shared = self._pop.exchange(X25519PublicKey.from_public_bytes(x_pub))
        except (InvalidSignature, ValueError):
            return False
        return _hmac.compare_digest(_pop_mac(shared, nonce, transcript), x_mac)


def verify_certificate(cert: bytes, ca_pubs: dict[int, bytes], now_s: int,
                       grace_s: int = CLOCK_GRACE_S) -> CertInfo:
    """Check a certificate against the pinned CA keys; raise CertError if not.

    The server uses this in tests and on reported certificates; the phone runs
    the same rules in PR 2.
    """
    try:
        outer = parse_tlv(cert, required={0x01, 0x02})
        body, sig = outer[0x01], outer[0x02]
        f = parse_tlv(body, required={0x00, 0x01, 0x02, 0x03, 0x04, 0x05,
                                      0x06, 0x07})
        if f[0x00] != DOMAIN_CERT or read_u8(f[0x01]) != VERSION:
            raise CertError("not a v1 GoYo certificate")
        key_id = read_u8(f[0x02])
        info = CertInfo(ca_key_id=key_id, ed_pub=f[0x03], x_pub=f[0x04],
                        issued_at=read_u64(f[0x05]),
                        expires_at=read_u64(f[0x06]), flags=read_u16(f[0x07]))
    except TlvError as exc:
        raise CertError(str(exc)) from None
    if not ed25519_key_ok(info.ed_pub) or not x25519_key_ok(info.x_pub):
        raise CertError("not a usable key")
    pin = ca_pubs.get(key_id)
    if pin is None:
        raise CertError("unknown CA")
    try:
        Ed25519PublicKey.from_public_bytes(pin).verify(sig, body)
    except (InvalidSignature, ValueError):
        raise CertError("bad signature") from None
    if now_s > info.expires_at + grace_s:
        raise CertError("expired")
    if info.issued_at > now_s + grace_s:
        raise CertError("issued in the future")
    return info


def load_ca(env=os.environ) -> Optional[CA]:
    """The CA this server signs with, or None when it has none.

    Production sets GOYO_NEARBY_CA_SEED and GOYO_NEARBY_POP_SEED (32 bytes,
    base64). Without them a server issues nothing, unless GOYO_NEARBY_DEV_CA
    asks for the public development CA (dev_sqlite.py and CI do). Failing
    closed is the same rule as public_docs_enabled: a misconfigured production
    server does less, not something unexpected -- a certificate signed by a key
    the app does not pin would only ever fail on every phone.

    Never raises. main.py calls this at import, and a typo in one variable
    must cost Nearby certificates (503), not the whole API.
    """
    ca_b64 = env.get("GOYO_NEARBY_CA_SEED", "").strip()
    pop_b64 = env.get("GOYO_NEARBY_POP_SEED", "").strip()
    try:
        key_id = int(env.get("GOYO_NEARBY_CA_KEY_ID", "1") or "1")
        if ca_b64 or pop_b64:
            if not (ca_b64 and pop_b64):
                raise ValueError("only one of the two seeds is set")
            return CA(base64.b64decode(ca_b64, validate=True),
                      base64.b64decode(pop_b64, validate=True), key_id)
        if env.get("GOYO_NEARBY_DEV_CA", "").strip().lower() in (
                "1", "true", "yes", "on"):
            print("WARNING: Nearby certificates are signed with the public "
                  "development CA -- set GOYO_NEARBY_CA_SEED and "
                  "GOYO_NEARBY_POP_SEED before exposing this server.")
            return CA(_DEV_CA_SEED, _DEV_POP_SEED, key_id)
    except ValueError as exc:   # binascii.Error is a ValueError too
        print(f"WARNING: Nearby CA not loaded ({exc}); certificates will be "
              "refused until GOYO_NEARBY_CA_SEED, GOYO_NEARBY_POP_SEED and "
              "GOYO_NEARBY_CA_KEY_ID are fixed.")
    return None
