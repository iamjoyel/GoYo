"""Group chat keys: each opens for its own group and version, and nothing else.

One wrapped key is stored per group and version. If a blob could be opened
under another group, another version or another purpose, a row moved or mixed
up in the database would hand out a key instead of failing.

Pure: key_service needs no database, so `main` is never imported here.
"""

import base64

import pytest

import key_service

GROUP, VERSION = 7, 1


@pytest.fixture
def raw():
    return key_service.new_key()


@pytest.fixture
def wrapped(raw):
    return key_service.wrap_group_key(GROUP, VERSION, raw)


def test_round_trip(raw, wrapped):
    assert key_service.unwrap_group_key(GROUP, VERSION, wrapped) == raw


def test_the_stored_text_does_not_hold_the_key(raw, wrapped):
    assert raw not in base64.b64decode(wrapped)


def test_another_group_is_refused(wrapped):
    assert key_service.unwrap_group_key(GROUP + 1, VERSION, wrapped) is None


def test_another_version_is_refused(wrapped):
    assert key_service.unwrap_group_key(GROUP, VERSION + 1, wrapped) is None


def test_group_and_version_are_not_interchangeable(wrapped):
    assert key_service.unwrap_group_key(VERSION, GROUP, wrapped) is None


def test_digits_that_run_together_are_refused(raw):
    # Without the separator both of these would be "123".
    one = key_service.wrap_group_key(1, 23, raw)
    twelve = key_service.wrap_group_key(12, 3, raw)
    assert key_service.unwrap_group_key(12, 3, one) is None
    assert key_service.unwrap_group_key(1, 23, twelve) is None


# ── Other purposes, same numbers ─────────────────────────────────────────────

def test_a_chat_key_and_a_group_key_do_not_open_each_other(raw, wrapped):
    master = key_service.new_key()
    chat = key_service.wrap_chat_key("a@groups.test", GROUP, master, raw)
    assert key_service.unwrap_group_key(GROUP, VERSION, chat) is None
    assert key_service.unwrap_chat_key(
        "a@groups.test", GROUP, master, wrapped) is None


def test_a_master_key_and_a_group_key_do_not_open_each_other(raw, wrapped):
    # The subject is spelled exactly as a group's is, so only the purpose is
    # left to tell the two apart.
    subject = f"{GROUP}:{VERSION}"
    master = key_service.wrap_master(subject, raw)
    assert key_service.unwrap_master(subject, master) == raw
    assert key_service.unwrap_group_key(GROUP, VERSION, master) is None
    assert key_service.unwrap_master(subject, wrapped) is None


def test_evidence_and_a_group_key_do_not_open_each_other(raw, wrapped):
    evidence = key_service.wrap_evidence(GROUP, raw)
    assert key_service.unwrap_group_key(GROUP, VERSION, evidence) is None
    assert key_service.unwrap_evidence(GROUP, wrapped) is None


# ── Damaged rows ─────────────────────────────────────────────────────────────

def test_a_truncated_blob_is_refused(wrapped):
    blob = base64.b64decode(wrapped)
    for size in (0, 5, 12, 20, len(blob) - 1):
        cut = base64.b64encode(blob[:size]).decode("ascii")
        assert key_service.unwrap_group_key(GROUP, VERSION, cut) is None, size


def test_a_tampered_blob_is_refused(wrapped):
    blob = base64.b64decode(wrapped)
    # One bit in the nonce, in the sealed key, and in the tag.
    for at in (0, 12, len(blob) - 1):
        bad = bytearray(blob)
        bad[at] ^= 1
        text = base64.b64encode(bytes(bad)).decode("ascii")
        assert key_service.unwrap_group_key(GROUP, VERSION, text) is None, at


@pytest.mark.parametrize("junk", ["", "not base64!", None])
def test_junk_is_refused(junk):
    assert key_service.unwrap_group_key(GROUP, VERSION, junk) is None
