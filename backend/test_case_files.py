"""Evidence and support-chat attachments (case_files).

A file a traveller sends with a report, or in a support conversation, is
private: it is re-encoded (metadata gone), sealed with key_service under a key
bound to its own storage name, and kept where the public CDN only ever serves
ciphertext. These tests pin the sealing, the storage, who may read a file, and
how the bytes are cleaned before they are stored.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import key_service  # noqa: E402


# ── sealing ──────────────────────────────────────────────────────────────────

def test_a_sealed_file_opens_under_its_own_name():
    raw = b"\xff\xd8\xff" + os.urandom(2048)
    blob = key_service.seal_file("evidence/abc.bin", raw)
    assert isinstance(blob, bytes)
    assert raw not in blob
    assert key_service.open_file("evidence/abc.bin", blob) == raw


def test_a_sealed_file_moved_to_another_name_opens_nothing():
    blob = key_service.seal_file("evidence/abc.bin", b"secret picture")
    assert key_service.open_file("evidence/xyz.bin", blob) is None


def test_a_tampered_or_truncated_file_opens_nothing():
    blob = bytearray(key_service.seal_file("evidence/abc.bin", b"secret picture"))
    blob[-1] ^= 0x01
    assert key_service.open_file("evidence/abc.bin", bytes(blob)) is None
    assert key_service.open_file("evidence/abc.bin", b"short") is None
    assert key_service.open_file("evidence/abc.bin", b"") is None


def test_two_seals_of_the_same_bytes_differ():
    # A fresh nonce each time: identical screenshots must not produce
    # identical objects in the bucket.
    a = key_service.seal_file("evidence/abc.bin", b"same")
    b = key_service.seal_file("evidence/abc.bin", b"same")
    assert a != b
