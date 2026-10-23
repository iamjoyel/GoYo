"""Nearby device certificates: the TLV codec, the CA, and the two key proofs.

What this file pins down, in order of how much breaks if it drifts:

1. **The bytes are a contract with the app.** The phone builds the same TLV
   structures (PR 2) and checks certificates against the CA key it pins. The
   vectors at the bottom are written to flutter_app/test/fixtures, and this
   file fails if the committed copy and the code ever disagree -- that is the
   only thing stopping the two sides from drifting apart silently.
2. **A certificate names keys, never a person.** Peers see it over Bluetooth,
   so an email or user id inside it would link a stranger to an account.
3. **Nobody can register someone else's key.** The Ed25519 signature proves the
   identity key; the X25519 MAC proves the static key, which the signature
   alone cannot (an attacker could sign over a victim's x_pub).
4. **No CA, no certificates.** A server without the seeds issues nothing,
   rather than signing with a key the app does not pin.
"""
import json
import os

import pytest
from cryptography.hazmat.primitives import hashes, hmac
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.x25519 import (
    X25519PrivateKey, X25519PublicKey)
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

import nearby_ca
from nearby_ca import TlvError, parse_tlv, tlv

_RAW = (Encoding.Raw, PublicFormat.Raw)
_NOW = 1_800_000_000          # 2027-01-15, fixed so the vectors are stable
_VECTORS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                        "flutter_app", "test", "fixtures",
                        "nearby_wire_vectors.json")


def _ed(seed: bytes):
    priv = Ed25519PrivateKey.from_private_bytes(seed)
    return priv, priv.public_key().public_bytes(*_RAW)


def _x(seed: bytes):
    priv = X25519PrivateKey.from_private_bytes(seed)
    return priv, priv.public_key().public_bytes(*_RAW)


def _dev_ca():
    ca = nearby_ca.load_ca({"GOYO_NEARBY_DEV_CA": "1"})
    assert ca is not None
    return ca


def _client_pop(ca, ed_priv, ed_pub, x_priv, x_pub, nonce):
    """What the phone does: sign the transcript, MAC it under X25519(x, pop)."""
    transcript = nearby_ca.pop_transcript(ed_pub, x_pub, nonce)
    ed_sig = ed_priv.sign(transcript)
    shared = x_priv.exchange(X25519PublicKey.from_public_bytes(ca.pop_pub))
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=nonce,
               info=b"GoYoPoP/2 x").derive(shared)
    mac = hmac.HMAC(key, hashes.SHA256())
    mac.update(transcript)
    return transcript, ed_sig, mac.finalize()


# ── TLV ─────────────────────────────────────────────────────────────────────

def test_tlv_round_trips():
    buf = tlv([(0x00, b"GoYoCert/2"), (0x01, b"\x01"), (0x05, b"x" * 300)])
    assert parse_tlv(buf, required={0x00, 0x01}, optional={0x05}) == {
        0x00: b"GoYoCert/2", 0x01: b"\x01", 0x05: b"x" * 300}


def test_tlv_refuses_to_build_out_of_order_or_oversized_fields():
    with pytest.raises(ValueError):
        tlv([(0x02, b"a"), (0x01, b"b")])
    with pytest.raises(ValueError):
        tlv([(0x01, b"a"), (0x01, b"b")])
    with pytest.raises(ValueError):
        tlv([(0x01, b"a" * 65536)])


@pytest.mark.parametrize("buf,why", [
    (bytes([0x01, 0, 1, 0x41, 0x01, 0, 1, 0x42]), "duplicate tag"),
    (bytes([0x02, 0, 1, 0x41, 0x01, 0, 1, 0x42]), "descending tags"),
    (bytes([0x01, 0, 1, 0x41, 0x09, 0, 1, 0x42]), "unknown tag"),
    (bytes([0x01, 0, 5, 0x41]), "length past the end"),
    (bytes([0x01, 0, 1, 0x41, 0x02]), "a stray trailing byte"),
    (bytes([0x01, 0, 1, 0x41, 0x02, 0]), "a half header"),
    (b"", "empty"),
])
def test_tlv_parser_rejects_malformed_input(buf, why):
    with pytest.raises(TlvError):
        parse_tlv(buf, required={0x01}, optional={0x02})


def test_tlv_parser_requires_every_required_tag():
    with pytest.raises(TlvError):
        parse_tlv(tlv([(0x01, b"a")]), required={0x01, 0x02})


def test_tlv_parser_caps_the_whole_buffer():
    buf = tlv([(0x01, b"a" * 5000)])
    with pytest.raises(TlvError):
        parse_tlv(buf, required={0x01})
    assert parse_tlv(buf, required={0x01}, max_len=6000)[0x01] == b"a" * 5000


def test_integer_fields_must_have_their_exact_width():
    assert nearby_ca.read_u64(nearby_ca.u64(_NOW)) == _NOW
    with pytest.raises(TlvError):
        nearby_ca.read_u64(b"\x00" * 7)
    with pytest.raises(TlvError):
        nearby_ca.read_u8(b"")


# ── The CA ──────────────────────────────────────────────────────────────────

def test_no_seeds_and_no_dev_flag_means_no_ca():
    assert nearby_ca.load_ca({}) is None
    assert nearby_ca.load_ca({"GOYO_NEARBY_DEV_CA": "0"}) is None


def test_production_seeds_are_read_from_the_environment():
    import base64
    env = {"GOYO_NEARBY_CA_SEED": base64.b64encode(b"\x07" * 32).decode(),
           "GOYO_NEARBY_POP_SEED": base64.b64encode(b"\x08" * 32).decode(),
           "GOYO_NEARBY_CA_KEY_ID": "3"}
    ca = nearby_ca.load_ca(env)
    assert ca.key_id == 3
    assert ca.public_key == _ed(b"\x07" * 32)[1]
    assert ca.pop_pub == _x(b"\x08" * 32)[1]
    assert ca.public_key != _dev_ca().public_key


def test_a_malformed_seed_is_refused_rather_than_padded():
    with pytest.raises(ValueError):
        nearby_ca.load_ca({"GOYO_NEARBY_CA_SEED": "c2hvcnQ=",
                           "GOYO_NEARBY_POP_SEED": "c2hvcnQ="})


def test_a_certificate_verifies_and_carries_only_keys_and_times():
    ca = _dev_ca()
    _, ed_pub = _ed(b"\x11" * 32)
    _, x_pub = _x(b"\x22" * 32)
    cert = ca.issue(ed_pub, x_pub, now_s=_NOW)
    info = nearby_ca.verify_certificate(cert, {ca.key_id: ca.public_key},
                                        now_s=_NOW + 3600)
    assert (info.ed_pub, info.x_pub) == (ed_pub, x_pub)
    assert info.issued_at == _NOW
    assert info.expires_at == _NOW + 14 * 86400
    assert info.ca_key_id == ca.key_id
    assert info.flags == 0
    # Nothing that could name a person: the body is exactly these eight
    # fields, and the only variable-length one is the fixed domain string.
    # (A byte scan for '@' proves nothing -- key bytes can hold 0x40.)
    outer = parse_tlv(cert, required={0x01, 0x02})
    body = parse_tlv(outer[0x01], required=set(range(8)))
    assert set(body) == set(range(8))
    assert body[0x00] == b"GoYoCert/2"
    assert len(outer[0x01]) == 3 * 8 + 10 + 1 + 1 + 32 + 32 + 8 + 8 + 2


def test_every_flipped_byte_breaks_the_certificate():
    ca = _dev_ca()
    cert = ca.issue(_ed(b"\x11" * 32)[1], _x(b"\x22" * 32)[1], now_s=_NOW)
    pins = {ca.key_id: ca.public_key}
    for i in range(len(cert)):
        bad = bytearray(cert)
        bad[i] ^= 0x01
        with pytest.raises(nearby_ca.CertError):
            nearby_ca.verify_certificate(bytes(bad), pins, now_s=_NOW)


def test_expiry_has_a_day_of_grace_for_wrong_phone_clocks():
    ca = _dev_ca()
    cert = ca.issue(_ed(b"\x11" * 32)[1], _x(b"\x22" * 32)[1], now_s=_NOW)
    pins = {ca.key_id: ca.public_key}
    expires = _NOW + 14 * 86400
    nearby_ca.verify_certificate(cert, pins, now_s=expires + 86400 - 1)
    with pytest.raises(nearby_ca.CertError):
        nearby_ca.verify_certificate(cert, pins, now_s=expires + 86400 + 1)
    # Issued "in the future" beyond the grace is as suspect as expired.
    with pytest.raises(nearby_ca.CertError):
        nearby_ca.verify_certificate(cert, pins, now_s=_NOW - 86400 - 1)


def test_a_certificate_from_an_unpinned_ca_is_refused():
    ca = _dev_ca()
    cert = ca.issue(_ed(b"\x11" * 32)[1], _x(b"\x22" * 32)[1], now_s=_NOW)
    other = _ed(b"\x33" * 32)[1]
    with pytest.raises(nearby_ca.CertError):
        nearby_ca.verify_certificate(cert, {ca.key_id: other}, now_s=_NOW)
    with pytest.raises(nearby_ca.CertError):
        nearby_ca.verify_certificate(cert, {ca.key_id + 1: ca.public_key},
                                     now_s=_NOW)


def test_issue_refuses_keys_of_the_wrong_length():
    ca = _dev_ca()
    with pytest.raises(ValueError):
        ca.issue(b"\x01" * 31, _x(b"\x22" * 32)[1], now_s=_NOW)
    with pytest.raises(ValueError):
        ca.issue(_ed(b"\x11" * 32)[1], b"\x01" * 33, now_s=_NOW)


# ── Proof of possession ─────────────────────────────────────────────────────

def test_both_proofs_together_register_a_key():
    ca = _dev_ca()
    ed_priv, ed_pub = _ed(b"\x11" * 32)
    x_priv, x_pub = _x(b"\x22" * 32)
    nonce = b"\x5a" * 32
    _, ed_sig, x_mac = _client_pop(ca, ed_priv, ed_pub, x_priv, x_pub, nonce)
    assert ca.verify_pop(ed_pub, x_pub, nonce, ed_sig, x_mac)


def test_a_signature_over_someone_elses_static_key_is_not_enough():
    """The attack the X25519 proof exists for: sign over a victim's x_pub."""
    ca = _dev_ca()
    ed_priv, ed_pub = _ed(b"\x11" * 32)
    _, victim_x = _x(b"\x44" * 32)
    attacker_x, _ = _x(b"\x55" * 32)
    nonce = b"\x5a" * 32
    transcript = nearby_ca.pop_transcript(ed_pub, victim_x, nonce)
    ed_sig = ed_priv.sign(transcript)
    # The attacker can only MAC under their own X25519 key.
    shared = attacker_x.exchange(X25519PublicKey.from_public_bytes(ca.pop_pub))
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=nonce,
               info=b"GoYoPoP/2 x").derive(shared)
    mac = hmac.HMAC(key, hashes.SHA256())
    mac.update(transcript)
    assert not ca.verify_pop(ed_pub, victim_x, nonce, ed_sig, mac.finalize())


def test_a_bad_signature_or_mac_or_nonce_fails_the_proof():
    ca = _dev_ca()
    ed_priv, ed_pub = _ed(b"\x11" * 32)
    x_priv, x_pub = _x(b"\x22" * 32)
    nonce = b"\x5a" * 32
    _, ed_sig, x_mac = _client_pop(ca, ed_priv, ed_pub, x_priv, x_pub, nonce)
    bad_sig = bytes([ed_sig[0] ^ 1]) + ed_sig[1:]
    bad_mac = bytes([x_mac[0] ^ 1]) + x_mac[1:]
    assert not ca.verify_pop(ed_pub, x_pub, nonce, bad_sig, x_mac)
    assert not ca.verify_pop(ed_pub, x_pub, nonce, ed_sig, bad_mac)
    assert not ca.verify_pop(ed_pub, x_pub, b"\x5b" * 32, ed_sig, x_mac)
    assert not ca.verify_pop(ed_pub, x_pub, nonce, ed_sig[:10], x_mac)


@pytest.mark.parametrize("low_order", [b"\x00" * 32,
                                       b"\x01" + b"\x00" * 31])
def test_a_small_order_static_key_is_refused(low_order):
    ca = _dev_ca()
    ed_priv, ed_pub = _ed(b"\x11" * 32)
    nonce = b"\x5a" * 32
    ed_sig = ed_priv.sign(nearby_ca.pop_transcript(ed_pub, low_order, nonce))
    # With an all-zero shared secret anyone could compute the MAC.
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=nonce,
               info=b"GoYoPoP/2 x").derive(b"\x00" * 32)
    mac = hmac.HMAC(key, hashes.SHA256())
    mac.update(nearby_ca.pop_transcript(ed_pub, low_order, nonce))
    assert not ca.verify_pop(ed_pub, low_order, nonce, ed_sig, mac.finalize())


# ── Vectors shared with the app ─────────────────────────────────────────────

_DEVICE_ED, _DEVICE_X = bytes(range(32)), bytes(range(32, 64))
_PEER_ED, _PEER_X = bytes(range(64, 96)), bytes(range(96, 128))


def build_vectors() -> dict:
    """Every structure the app must produce or accept, from fixed seeds.

    Ed25519 signatures are deterministic, so the output is the same on every
    run; the dev CA is the public one, so nothing here is a secret.
    """
    import hashlib
    from nearby_ca import u8, u64

    ca = _dev_ca()
    dev_ed, dev_ed_pub = _ed(_DEVICE_ED)
    dev_x, dev_x_pub = _x(_DEVICE_X)
    peer_ed, peer_ed_pub = _ed(_PEER_ED)
    _, peer_x_pub = _x(_PEER_X)

    cert = ca.issue(dev_ed_pub, dev_x_pub, now_s=_NOW)
    nonce = bytes([0xAA]) * 32
    transcript, ed_sig, x_mac = _client_pop(ca, dev_ed, dev_ed_pub, dev_x,
                                            dev_x_pub, nonce)

    def envelope(domain, kind, msg_id, sent_at, recipient, hs_hash, text,
                 signer):
        fields = [(0x00, domain), (0x01, u8(1)), (0x02, u8(kind)),
                  (0x03, msg_id), (0x04, u64(sent_at)), (0x05, dev_ed_pub)]
        if recipient is not None:
            fields.append((0x06, recipient))
        if hs_hash is not None:
            fields.append((0x07, hs_hash))
        if text is not None:
            fields.append((0x08, text.encode("utf-8")))
        body = tlv(fields)
        return tlv([(0x01, body), (0x02, signer.sign(body))])

    message_text = "Hello from Nearby — \U0001F44B"
    message = envelope(b"GoYoMsg/2", 1, bytes(range(16)), _NOW * 1000,
                       peer_ed_pub, None, message_text, dev_ed)
    hs_hash = hashlib.sha256(b"noise handshake hash").digest()
    request_text = "Hi, can we talk?"
    request = envelope(b"GoYoReq/2", 2, bytes(range(16, 32)),
                       _NOW * 1000 + 1, None, hs_hash, request_text, dev_ed)

    key_lo, key_hi = sorted([dev_ed_pub, peer_ed_pub])
    statement = tlv([(0x00, b"GoYoLink/2"), (0x01, u8(1)),
                     (0x02, bytes([1]) * 16), (0x03, key_lo), (0x04, key_hi),
                     (0x05, bytes([2]) * 16), (0x06, u64(_NOW)),
                     (0x07, u64(_NOW + 72 * 3600))])
    signer_of = {dev_ed_pub: dev_ed, peer_ed_pub: peer_ed}

    hx = bytes.hex
    return {
        "about": ("Generated by backend/test_nearby_certs.py build_vectors(); "
                  "regenerate with python -c \"import test_nearby_certs as t; "
                  "t.write_vectors()\". Dev CA only -- nothing here is secret."),
        "now_s": _NOW,
        "ca": {"key_id": ca.key_id, "public_key": hx(ca.public_key),
               "pop_public_key": hx(ca.pop_pub)},
        "device": {"ed_seed": hx(_DEVICE_ED), "x_seed": hx(_DEVICE_X),
                   "ed_pub": hx(dev_ed_pub), "x_pub": hx(dev_x_pub)},
        "peer": {"ed_seed": hx(_PEER_ED), "x_seed": hx(_PEER_X),
                 "ed_pub": hx(peer_ed_pub), "x_pub": hx(peer_x_pub)},
        "certificate": {"wire": hx(cert), "issued_at": _NOW,
                        "expires_at": _NOW + 14 * 86400},
        "pop": {"nonce": hx(nonce), "transcript": hx(transcript),
                "ed_sig": hx(ed_sig), "x_mac": hx(x_mac)},
        "message": {"wire": hx(message), "text": message_text,
                    "msg_id": hx(bytes(range(16))), "sent_at_ms": _NOW * 1000},
        "request": {"wire": hx(request), "text": request_text,
                    "msg_id": hx(bytes(range(16, 32))),
                    "sent_at_ms": _NOW * 1000 + 1,
                    "handshake_hash": hx(hs_hash)},
        "link_consent": {"statement": hx(statement),
                         "sig_lo": hx(signer_of[key_lo].sign(statement)),
                         "sig_hi": hx(signer_of[key_hi].sign(statement))},
    }


def write_vectors():
    os.makedirs(os.path.dirname(_VECTORS), exist_ok=True)
    with open(_VECTORS, "w", encoding="utf-8", newline="\n") as f:
        json.dump(build_vectors(), f, indent=2, ensure_ascii=False)
        f.write("\n")


def test_the_committed_vectors_match_the_code():
    with open(_VECTORS, encoding="utf-8") as f:
        committed = json.load(f)
    assert committed == build_vectors(), (
        "flutter_app/test/fixtures/nearby_wire_vectors.json is out of date; "
        "the app tests against it. Regenerate with write_vectors().")


def test_the_vector_certificate_verifies():
    v = build_vectors()
    ca = _dev_ca()
    info = nearby_ca.verify_certificate(bytes.fromhex(v["certificate"]["wire"]),
                                        {ca.key_id: ca.public_key},
                                        now_s=v["now_s"])
    assert info.ed_pub.hex() == v["device"]["ed_pub"]
    assert ca.verify_pop(bytes.fromhex(v["device"]["ed_pub"]),
                         bytes.fromhex(v["device"]["x_pub"]),
                         bytes.fromhex(v["pop"]["nonce"]),
                         bytes.fromhex(v["pop"]["ed_sig"]),
                         bytes.fromhex(v["pop"]["x_mac"]))
