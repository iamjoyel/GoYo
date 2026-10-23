"""Reported Nearby messages: parsing the signed envelope, and wrapping it at rest.

The reporter's phone is the only witness to an offline conversation, so a
report used to carry whatever text that phone sent -- moderation could not
tell a real message from an invented one. Every Nearby message is now signed
by its sender's identity key, and what this file pins is that the server can
tell the two apart:

* a genuine envelope verifies, and its fields come back exactly;
* any change to the text, the signer, the domain or the field layout fails;
* the two domains cannot be confused: a chat message names its recipient, a
  request (sent before the recipient's identity is known) names the handshake
  instead, and an envelope claiming one domain with the other's fields is
  refused;
* evidence is wrapped at rest under a key bound to its report.

The bytes come from the shared vectors (test_nearby_certs.build_vectors), so
these tests prove the server accepts exactly what the app is held to produce.
"""
import pytest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

import key_service
import safety_evidence
from nearby_ca import tlv, u8, u64
from safety_evidence import EvidenceError
from test_nearby_certs import build_vectors

_RAW = (Encoding.Raw, PublicFormat.Raw)


@pytest.fixture(scope="module")
def v():
    return build_vectors()


def _signer(seed_hex):
    priv = Ed25519PrivateKey.from_private_bytes(bytes.fromhex(seed_hex))
    return priv, priv.public_key().public_bytes(*_RAW)


def _envelope(signer, sender_pub, *, domain=b"GoYoMsg/2", kind=1,
              recipient=b"\x09" * 32, hs_hash=None, text="hi",
              extra=None):
    fields = [(0x00, domain), (0x01, u8(1)), (0x02, u8(kind)),
              (0x03, b"\x01" * 16), (0x04, u64(1_800_000_000_000)),
              (0x05, sender_pub)]
    if recipient is not None:
        fields.append((0x06, recipient))
    if hs_hash is not None:
        fields.append((0x07, hs_hash))
    if text is not None:
        fields.append((0x08, text.encode("utf-8")))
    if extra:
        fields.extend(extra)
    body = tlv(fields)
    return tlv([(0x01, body), (0x02, signer.sign(body))])


def test_the_vector_message_parses_and_verifies(v):
    env = safety_evidence.parse_envelope(bytes.fromhex(v["message"]["wire"]))
    assert env.domain == "GoYoMsg/2"
    assert env.kind == 1
    assert env.text == v["message"]["text"]
    assert env.msg_id.hex() == v["message"]["msg_id"]
    assert env.sent_at_ms == v["message"]["sent_at_ms"]
    assert env.sender_pub.hex() == v["device"]["ed_pub"]
    assert env.recipient_pub.hex() == v["peer"]["ed_pub"]
    assert env.handshake_hash is None
    assert safety_evidence.verify_envelope(env)


def test_the_vector_request_names_the_handshake_not_a_recipient(v):
    env = safety_evidence.parse_envelope(bytes.fromhex(v["request"]["wire"]))
    assert env.domain == "GoYoReq/2"
    assert env.kind == 2
    assert env.recipient_pub is None
    assert env.handshake_hash.hex() == v["request"]["handshake_hash"]
    assert safety_evidence.verify_envelope(env)


def test_changed_text_fails_the_signature(v):
    priv, pub = _signer(v["device"]["ed_seed"])
    wire = _envelope(priv, pub, text="send me the code")
    env = safety_evidence.parse_envelope(wire)
    assert safety_evidence.verify_envelope(env)
    forged = env._replace(text="send me the money")
    assert not safety_evidence.verify_envelope(forged)


def test_a_flipped_byte_anywhere_is_caught(v):
    wire = bytearray(bytes.fromhex(v["message"]["wire"]))
    for i in range(len(wire)):
        bad = bytearray(wire)
        bad[i] ^= 0x01
        try:
            env = safety_evidence.parse_envelope(bytes(bad))
        except EvidenceError:
            continue
        assert not safety_evidence.verify_envelope(env), f"byte {i}"


def test_someone_elses_signature_does_not_verify(v):
    mallory, _ = _signer("33" * 32)
    _, alice_pub = _signer(v["device"]["ed_seed"])
    env = safety_evidence.parse_envelope(_envelope(mallory, alice_pub))
    assert not safety_evidence.verify_envelope(env)


@pytest.mark.parametrize("kwargs,why", [
    (dict(domain=b"GoYoMsg/3"), "unknown domain"),
    (dict(domain=b"GoYoReq/2", kind=2, recipient=b"\x09" * 32,
          hs_hash=b"\x07" * 32), "a request that also names a recipient"),
    (dict(domain=b"GoYoReq/2", kind=2, recipient=None), "a request with no handshake"),
    (dict(recipient=None), "a message with no recipient"),
    (dict(hs_hash=b"\x07" * 32), "a message carrying a handshake hash"),
    (dict(kind=9), "unknown kind"),
    (dict(text="x" * 1501), "text over 1500 bytes"),
    (dict(recipient=b"\x09" * 31), "short recipient key"),
    (dict(text=None), "a message with no text"),
])
def test_malformed_envelopes_are_refused(v, kwargs, why):
    priv, pub = _signer(v["device"]["ed_seed"])
    with pytest.raises(EvidenceError):
        safety_evidence.parse_envelope(_envelope(priv, pub, **kwargs))


@pytest.mark.parametrize("kwargs,why", [
    (dict(domain=b"GoYoReq/2", kind=1, recipient=None, hs_hash=b"\x07" * 32),
     "a request envelope claiming to be a message"),
    (dict(domain=b"GoYoReq/2", kind=2, recipient=None, hs_hash=b"\x07" * 32,
          text=None), "a request with no text"),
    (dict(kind=4, text="sneaky"), "a receipt that carries text"),
    (dict(kind=2), "a request kind under the message domain"),
])
def test_each_domain_carries_only_its_own_kinds(v, kwargs, why):
    priv, pub = _signer(v["device"]["ed_seed"])
    with pytest.raises(EvidenceError):
        safety_evidence.parse_envelope(_envelope(priv, pub, **kwargs))


def test_the_vector_accept_and_receipt_parse(v):
    accept = safety_evidence.parse_envelope(bytes.fromhex(v["accept"]["wire"]))
    receipt = safety_evidence.parse_envelope(bytes.fromhex(v["receipt"]["wire"]))
    assert (accept.kind, accept.text) == (3, None)
    assert (receipt.kind, receipt.text) == (4, None)
    assert receipt.msg_id.hex() == v["message"]["msg_id"]
    assert safety_evidence.verify_envelope(accept)
    assert safety_evidence.verify_envelope(receipt)


def test_an_accept_may_carry_a_greeting(v):
    priv, pub = _signer(v["device"]["ed_seed"])
    env = safety_evidence.parse_envelope(_envelope(priv, pub, kind=3,
                                                   text="Nice to meet you"))
    assert env.text == "Nice to meet you"
    assert safety_evidence.verify_envelope(env)


def test_a_small_order_sender_key_never_verifies():
    """Under the identity point, `pub ‖ 0^32` verifies in OpenSSL for any
    message. Evidence "from" such a key would prove nothing."""
    identity = b"\x01" + b"\x00" * 31

    class _Forger:
        def sign(self, body):
            return identity + b"\x00" * 32

    env = safety_evidence.parse_envelope(
        _envelope(_Forger(), identity, text="I owe you money"))
    assert not safety_evidence.verify_envelope(env)


def test_text_at_exactly_1500_bytes_is_accepted(v):
    priv, pub = _signer(v["device"]["ed_seed"])
    env = safety_evidence.parse_envelope(_envelope(priv, pub, text="é" * 750))
    assert len(env.text.encode("utf-8")) == 1500


def test_invalid_utf8_is_refused(v):
    priv, pub = _signer(v["device"]["ed_seed"])
    fields = [(0x00, b"GoYoMsg/2"), (0x01, u8(1)), (0x02, u8(1)),
              (0x03, b"\x01" * 16), (0x04, u64(1)), (0x05, pub),
              (0x06, b"\x09" * 32), (0x08, b"\xff\xfe")]
    body = tlv(fields)
    with pytest.raises(EvidenceError):
        safety_evidence.parse_envelope(tlv([(0x01, body),
                                            (0x02, priv.sign(body))]))


def test_garbage_is_an_evidence_error_not_a_crash():
    for junk in (b"", b"\x00", b"\x01\x00\x10" + b"a" * 16, b"\xff" * 5000):
        with pytest.raises(EvidenceError):
            safety_evidence.parse_envelope(junk)


# ── Link consent ("Add on Connect") ─────────────────────────────────────────

def test_the_vector_link_consent_verifies(v):
    lc = safety_evidence.parse_link_consent(
        bytes.fromhex(v["link_consent"]["statement"]))
    assert {lc.key_lo.hex(), lc.key_hi.hex()} == {v["device"]["ed_pub"],
                                                  v["peer"]["ed_pub"]}
    assert lc.key_lo < lc.key_hi
    assert lc.expires_at - lc.created_at == 72 * 3600
    assert safety_evidence.verify_link_consent(
        lc, bytes.fromhex(v["link_consent"]["sig_lo"]),
        bytes.fromhex(v["link_consent"]["sig_hi"]))


def test_one_forged_signature_breaks_the_consent(v):
    lc = safety_evidence.parse_link_consent(
        bytes.fromhex(v["link_consent"]["statement"]))
    sig_lo = bytes.fromhex(v["link_consent"]["sig_lo"])
    sig_hi = bytes.fromhex(v["link_consent"]["sig_hi"])
    # Both signatures by the same person: consent from only one side.
    assert not safety_evidence.verify_link_consent(lc, sig_lo, sig_lo)
    assert not safety_evidence.verify_link_consent(lc, sig_hi, sig_hi)
    assert not safety_evidence.verify_link_consent(lc, sig_hi, sig_lo)


def test_a_consent_with_unsorted_keys_is_refused(v):
    lo = bytes.fromhex(v["device"]["ed_pub"])
    hi = bytes.fromhex(v["peer"]["ed_pub"])
    lo, hi = sorted([lo, hi])
    stmt = tlv([(0x00, b"GoYoLink/2"), (0x01, u8(1)), (0x02, b"\x01" * 16),
                (0x03, hi), (0x04, lo), (0x05, b"\x02" * 16), (0x06, u64(1)),
                (0x07, u64(2))])
    with pytest.raises(EvidenceError):
        safety_evidence.parse_link_consent(stmt)


def test_a_consent_that_expires_as_it_is_made_is_refused(v):
    lo, hi = sorted([bytes.fromhex(v["device"]["ed_pub"]),
                     bytes.fromhex(v["peer"]["ed_pub"])])
    stmt = tlv([(0x00, b"GoYoLink/2"), (0x01, u8(1)), (0x02, b"\x01" * 16),
                (0x03, lo), (0x04, hi), (0x05, b"\x02" * 16), (0x06, u64(5)),
                (0x07, u64(5))])
    with pytest.raises(EvidenceError):
        safety_evidence.parse_link_consent(stmt)


def test_a_consent_naming_a_small_order_key_never_verifies(v):
    """One person plus the identity point could otherwise 'both' consent."""
    identity = b"\x01" + b"\x00" * 31
    priv, mine = _signer(v["device"]["ed_seed"])
    lo, hi = sorted([identity, mine])
    stmt = tlv([(0x00, b"GoYoLink/2"), (0x01, u8(1)), (0x02, b"\x01" * 16),
                (0x03, lo), (0x04, hi), (0x05, b"\x02" * 16), (0x06, u64(5)),
                (0x07, u64(6))])
    lc = safety_evidence.parse_link_consent(stmt)
    forged = identity + b"\x00" * 32
    real = priv.sign(stmt)
    sig_lo, sig_hi = (forged, real) if lo == identity else (real, forged)
    assert not safety_evidence.verify_link_consent(lc, sig_lo, sig_hi)


def test_a_consent_naming_one_key_twice_is_refused(v):
    k = bytes.fromhex(v["device"]["ed_pub"])
    stmt = tlv([(0x00, b"GoYoLink/2"), (0x01, u8(1)), (0x02, b"\x01" * 16),
                (0x03, k), (0x04, k), (0x05, b"\x02" * 16), (0x06, u64(1)),
                (0x07, u64(2))])
    with pytest.raises(EvidenceError):
        safety_evidence.parse_link_consent(stmt)


# ── Wrapping at rest ────────────────────────────────────────────────────────

def test_evidence_wrap_round_trips_and_is_bound_to_its_report(v):
    raw = bytes.fromhex(v["message"]["wire"])
    wrapped = key_service.wrap_evidence(41, raw)
    assert raw.hex() not in wrapped
    assert key_service.unwrap_evidence(41, wrapped) == raw
    # Lifted into another report's row, it opens nothing.
    assert key_service.unwrap_evidence(42, wrapped) is None
