"""Signed Nearby messages, read on the server for exactly one reason: a report.

Offline Nearby messages travel phone to phone and the server never sees them.
When someone reports one, their phone sends the message as it arrived -- the
sender's signed envelope -- and this module answers two questions about it:
is it well formed, and did the key it names really sign it.

That is what lets moderation keep allegations apart from evidence. Before
this, a mesh report carried a text snapshot the reporter's phone could have
typed itself. A verified envelope proves the reported identity key sent those
exact words; main.py then checks that key against the registry to find the
account, and that the recipient key is the reporter's own (so a message sent
to someone else cannot be passed off as harassment of the reporter).

The layout is the TLV contract in nearby_ca.py, with two domains:

  GoYoMsg/2  a message on an accepted connection; names its recipient key.
  GoYoReq/2  an introduction request. The requester does not yet know the
             recipient's identity (it stays hidden until they accept), so it
             signs the Noise handshake hash instead and names no recipient.

Verification re-encodes the body from the parsed fields rather than trusting
the received bytes. TLV has exactly one encoding of any value, so for genuine
input the two are identical, and a field changed after parsing cannot slip
through on the original bytes.

Pure: no FastAPI, SQLAlchemy or Pydantic.
"""

from __future__ import annotations

from typing import NamedTuple, Optional

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

from nearby_ca import (KEY_LEN, SIG_LEN, TlvError, ed25519_key_ok,
                       parse_tlv, read_u8, read_u64, tlv, u8, u64)

MAX_TEXT_BYTES = 1500
MSG_ID_LEN = 16
VERSION = 1

DOMAIN_MSG = b"GoYoMsg/2"
DOMAIN_REQ = b"GoYoReq/2"
DOMAIN_LINK = b"GoYoLink/2"

KIND_MESSAGE = 1
KIND_REQUEST = 2
KIND_ACCEPT = 3
KIND_RECEIPT = 4

# Which kinds each domain may carry, and whether they hold text.
_MSG_KINDS = {KIND_MESSAGE: "required", KIND_ACCEPT: "optional",
              KIND_RECEIPT: "forbidden"}


class EvidenceError(ValueError):
    """Bytes that are not one well-formed GoYo envelope or consent."""


class Envelope(NamedTuple):
    domain: str
    kind: int
    msg_id: bytes
    sent_at_ms: int
    sender_pub: bytes
    recipient_pub: Optional[bytes]
    handshake_hash: Optional[bytes]
    text: Optional[str]
    sig: bytes


class LinkConsent(NamedTuple):
    consent_id: bytes
    key_lo: bytes
    key_hi: bytes
    nonce: bytes
    created_at: int
    expires_at: int
    statement: bytes


def _exact(value: bytes, n: int, what: str) -> bytes:
    if len(value) != n:
        raise EvidenceError(f"{what} has the wrong length")
    return value


def parse_envelope(wire: bytes) -> Envelope:
    """Decode a signed envelope, refusing anything outside the contract."""
    try:
        outer = parse_tlv(wire, required={0x01, 0x02})
        f = parse_tlv(outer[0x01], required={0x00, 0x01, 0x02, 0x03, 0x04,
                                             0x05},
                      optional={0x06, 0x07, 0x08})
        version, kind = read_u8(f[0x01]), read_u8(f[0x02])
        sent_at = read_u64(f[0x04])
    except TlvError as exc:
        raise EvidenceError(str(exc)) from None
    if version != VERSION:
        raise EvidenceError("unexpected protocol version")
    domain = f[0x00]
    if domain == DOMAIN_MSG:
        rule = _MSG_KINDS.get(kind)
        if rule is None:
            raise EvidenceError("unknown kind")
        if 0x06 not in f or 0x07 in f:
            raise EvidenceError("a message names its recipient, not a handshake")
    elif domain == DOMAIN_REQ:
        if kind != KIND_REQUEST:
            raise EvidenceError("a request envelope must be a request")
        if 0x07 not in f or 0x06 in f:
            raise EvidenceError("a request names its handshake, not a recipient")
        rule = "required"
    else:
        raise EvidenceError("unknown domain")
    if rule == "required" and 0x08 not in f:
        raise EvidenceError("missing text")
    if rule == "forbidden" and 0x08 in f:
        raise EvidenceError("a receipt carries no text")

    text = None
    if 0x08 in f:
        if len(f[0x08]) > MAX_TEXT_BYTES:
            raise EvidenceError("text too long")
        try:
            text = f[0x08].decode("utf-8")
        except UnicodeDecodeError:
            raise EvidenceError("text is not valid UTF-8") from None
    return Envelope(
        domain=domain.decode("ascii"), kind=kind,
        msg_id=_exact(f[0x03], MSG_ID_LEN, "message id"),
        sent_at_ms=sent_at,
        sender_pub=_exact(f[0x05], KEY_LEN, "sender key"),
        recipient_pub=(_exact(f[0x06], KEY_LEN, "recipient key")
                       if 0x06 in f else None),
        handshake_hash=(_exact(f[0x07], 32, "handshake hash")
                        if 0x07 in f else None),
        text=text,
        sig=_exact(outer[0x02], SIG_LEN, "signature"),
    )


def envelope_body(env: Envelope) -> bytes:
    """The exact bytes the sender signed, rebuilt from the fields."""
    fields = [(0x00, env.domain.encode("ascii")), (0x01, u8(VERSION)),
              (0x02, u8(env.kind)), (0x03, env.msg_id),
              (0x04, u64(env.sent_at_ms)), (0x05, env.sender_pub)]
    if env.recipient_pub is not None:
        fields.append((0x06, env.recipient_pub))
    if env.handshake_hash is not None:
        fields.append((0x07, env.handshake_hash))
    if env.text is not None:
        fields.append((0x08, env.text.encode("utf-8")))
    return tlv(fields)


def verify_envelope(env: Envelope) -> bool:
    """True when sender_pub signed exactly these fields.

    A small-order sender key is refused outright (see nearby_ca): under one,
    anyone can produce a signature that verifies.
    """
    if not ed25519_key_ok(env.sender_pub):
        return False
    try:
        Ed25519PublicKey.from_public_bytes(env.sender_pub).verify(
            env.sig, envelope_body(env))
        return True
    except (InvalidSignature, ValueError):
        return False


def parse_link_consent(statement: bytes) -> LinkConsent:
    """Decode an "Add on Connect" statement both people signed offline."""
    try:
        f = parse_tlv(statement, required={0x00, 0x01, 0x02, 0x03, 0x04, 0x05,
                                           0x06, 0x07})
        version = read_u8(f[0x01])
        created, expires = read_u64(f[0x06]), read_u64(f[0x07])
    except TlvError as exc:
        raise EvidenceError(str(exc)) from None
    if f[0x00] != DOMAIN_LINK or version != VERSION:
        raise EvidenceError("not a v1 link consent")
    key_lo = _exact(f[0x03], KEY_LEN, "first key")
    key_hi = _exact(f[0x04], KEY_LEN, "second key")
    # Sorted, so both phones sign the same bytes whoever starts; strictly,
    # so one person cannot "consent" to linking with themselves.
    if not key_lo < key_hi:
        raise EvidenceError("keys must be two different keys in order")
    if expires <= created:
        raise EvidenceError("expires before it was made")
    return LinkConsent(consent_id=_exact(f[0x02], 16, "consent id"),
                       key_lo=key_lo, key_hi=key_hi,
                       nonce=_exact(f[0x05], 16, "nonce"),
                       created_at=created, expires_at=expires,
                       statement=bytes(statement))


def verify_link_consent(lc: LinkConsent, sig_lo: bytes, sig_hi: bytes) -> bool:
    """True only when BOTH keys signed the statement."""
    if not (ed25519_key_ok(lc.key_lo) and ed25519_key_ok(lc.key_hi)):
        return False
    try:
        Ed25519PublicKey.from_public_bytes(lc.key_lo).verify(sig_lo,
                                                             lc.statement)
        Ed25519PublicKey.from_public_bytes(lc.key_hi).verify(sig_hi,
                                                             lc.statement)
        return True
    except (InvalidSignature, ValueError):
        return False
