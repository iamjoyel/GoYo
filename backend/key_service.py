"""Recoverable key custody for Connect chats.

The model, in one line: every traveller has one **master key**; every
conversation has one **chat key**; the chat key is stored wrapped under each
participant's master key, and the master key is stored wrapped under a secret
that lives in the server's environment rather than in the database.

Why it is built this way
------------------------
The requirement is that signing back in with the same Google account restores
every past conversation. Nothing the user memorises is involved, so the server
must be able to hand the master key back on the strength of that sign-in alone
— which means **the server is able to decrypt messages**. That is a deliberate
trade, and it must be described accurately: this is recoverable encryption, not
end-to-end encryption. Anyone reading this file should not carry away a
stronger impression than the design supports.

What it does protect against, which is the realistic threat for this app:

  * **A stolen database.** Master keys are wrapped with GOYO_KEY_WRAP_SECRET,
    which is an environment variable on the server, not a table. A dump of
    Postgres — the likeliest breach by far, since the database is managed by a
    third party — yields ciphertext and nothing else.
  * **Another traveller.** A chat key is only ever handed to a participant of
    that conversation, wrapped so it is useless in transit to anyone else.
  * **Casual operator access.** Reading a message takes a deliberate act with
    the wrapping secret, not a SELECT.

What it does NOT protect against: GoYo itself, or anyone who holds both the
database and the server's environment.

Key separation
--------------
Wrapping keys are derived per purpose and per subject with HKDF, so the key
that wraps Ada's master key cannot unwrap Bob's, and a master-key wrapper
cannot be used against a chat key. That means a bug that leaks one derived key
does not become a leak of everything.
"""

import base64
import os
import secrets
from typing import Optional

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

KEY_BYTES = 32
_NONCE_BYTES = 12

# Dev-only default, mirroring how the JWT secret is handled. A public deploy
# that keeps it can unwrap every key in the database with public knowledge.
_WRAP_DEV_DEFAULT = "goyo_dev_key_wrapping_secret_change_me"
WRAP_SECRET = os.getenv("GOYO_KEY_WRAP_SECRET", _WRAP_DEV_DEFAULT)
USING_DEV_WRAP_SECRET = WRAP_SECRET == _WRAP_DEV_DEFAULT
if USING_DEV_WRAP_SECRET:
    print("WARNING: using the default key-wrapping secret — set "
          "GOYO_KEY_WRAP_SECRET before exposing this server publicly.")


def _derive(purpose: str, subject: str) -> bytes:
    """A wrapping key for one purpose and one subject.

    Binding the subject in means a wrapped blob cannot be moved between rows:
    lifting Ada's master-key ciphertext into Bob's row leaves it unopenable,
    rather than silently handing Bob Ada's key.
    """
    return HKDF(
        algorithm=hashes.SHA256(),
        length=KEY_BYTES,
        salt=None,
        info=f"goyo:{purpose}:{subject}".encode("utf-8"),
    ).derive(WRAP_SECRET.encode("utf-8"))


def _seal(key: bytes, plaintext: bytes) -> str:
    nonce = secrets.token_bytes(_NONCE_BYTES)
    blob = nonce + ChaCha20Poly1305(key).encrypt(nonce, plaintext, None)
    return base64.b64encode(blob).decode("ascii")


def _open(key: bytes, blob_b64: str) -> Optional[bytes]:
    try:
        blob = base64.b64decode(blob_b64)
        nonce, body = blob[:_NONCE_BYTES], blob[_NONCE_BYTES:]
        return ChaCha20Poly1305(key).decrypt(nonce, body, None)
    except Exception:
        # A wrong key, a truncated row, a tampered blob — all the same answer.
        # Distinguishing them would tell an attacker which guess was closer.
        return None


def new_key() -> bytes:
    """32 bytes from the OS CSPRNG — a master key or a chat key."""
    return secrets.token_bytes(KEY_BYTES)


def wrap_master(user_email: str, master: bytes) -> str:
    """Wrap a master key for storage, bound to its owner."""
    return _seal(_derive("master", user_email.strip().lower()), master)


def unwrap_master(user_email: str, wrapped: str) -> Optional[bytes]:
    return _open(_derive("master", user_email.strip().lower()), wrapped)


def wrap_chat_key(user_email: str, match_id: int, master: bytes,
                  chat_key: bytes) -> str:
    """Wrap a chat key under one participant's master key.

    Each participant gets their own wrapped copy: the same chat key, sealed
    separately for each of them, so revoking or rotating one side's access
    never means re-keying the conversation.
    """
    return _seal(_chat_wrapper(master, match_id), chat_key)


def unwrap_chat_key(user_email: str, match_id: int, master: bytes,
                    wrapped: str) -> Optional[bytes]:
    return _open(_chat_wrapper(master, match_id), wrapped)


def _chat_wrapper(master: bytes, match_id: int) -> bytes:
    """Derive the per-conversation wrapping key from the master key.

    The master key is never used directly as a cipher key. Deriving per
    conversation means the wrapper for chat 7 cannot open chat 8, so one
    mistake stays contained to one conversation.
    """
    return HKDF(
        algorithm=hashes.SHA256(),
        length=KEY_BYTES,
        salt=None,
        info=f"goyo:chat:{match_id}".encode("utf-8"),
    ).derive(master)


def wrap_group_key(group_id: int, version: int, raw: bytes) -> str:
    """Wrap one version of a group's chat key, bound to that group and version.

    Stored once, under the server's secret, rather than once per member the
    way a one-to-one chat key is. The server can open both forms, so a copy
    per member would add ways to fail at joining without adding protection.
    Who may have the key is decided by the caller, from membership.

    This is not end-to-end encryption: like the rest of this file, it keeps
    the key out of a stolen database, not away from GoYo.
    """
    return _seal(_derive("group", f"{group_id}:{version}"), raw)


def unwrap_group_key(group_id: int, version: int,
                     wrapped: str) -> Optional[bytes]:
    return _open(_derive("group", f"{group_id}:{version}"), wrapped)


def wrap_evidence(report_id: int, raw: bytes) -> str:
    """Wrap a reported Nearby message for storage, bound to its report.

    Evidence is the one place the server holds the text of an offline
    conversation, so it is never stored as a readable column: a database dump
    yields ciphertext, and reading it is a deliberate, audited admin act.
    Binding the report id in means a blob lifted into another report's row
    opens nothing -- evidence cannot be moved onto someone else's case.
    """
    return _seal(_derive("evidence", str(int(report_id))), raw)


def unwrap_evidence(report_id: int, wrapped: str) -> Optional[bytes]:
    return _open(_derive("evidence", str(int(report_id))), wrapped)


def seal_file(name: str, raw: bytes) -> bytes:
    """Seal a case file (a report's screenshot, a support attachment) for the
    bucket, bound to the storage name it will live under.

    Raw nonce + ciphertext, not base64: these are objects, not columns. The
    bucket is public through the CDN, so the object itself must be unreadable;
    binding the name in means a blob copied onto another key opens nothing.
    """
    nonce = secrets.token_bytes(_NONCE_BYTES)
    return nonce + ChaCha20Poly1305(_derive("case-file", name)).encrypt(
        nonce, raw, None)


def open_file(name: str, blob: bytes) -> Optional[bytes]:
    """The bytes seal_file sealed under `name`, or None for anything else."""
    try:
        if not blob or len(blob) <= _NONCE_BYTES:
            return None
        return ChaCha20Poly1305(_derive("case-file", name)).decrypt(
            blob[:_NONCE_BYTES], blob[_NONCE_BYTES:], None)
    except Exception:
        return None


def b64(raw: bytes) -> str:
    return base64.b64encode(raw).decode("ascii")


def unb64(text: str) -> bytes:
    return base64.b64decode(text)


# ── Reading a client-sealed message ─────────────────────────────────────────
# The app seals with ChaCha20-Poly1305 and frames the result as
# [nonceLen][nonce][macLen][mac][ciphertext], base64. Python's AEAD wants the
# tag appended to the ciphertext, so the two halves are rejoined here.
#
# This exists for ONE purpose: running the language filter over a message on
# its way in. The plaintext is used for that check and discarded — it is never
# logged, never stored, and never returned to a caller.

def open_message(chat_key: bytes, blob_b64: str) -> Optional[str]:
    """Open a sealed message. None if it cannot be read, for any reason."""
    try:
        blob = base64.b64decode(blob_b64)
        i = 0
        n_len = blob[i]; i += 1
        nonce = blob[i:i + n_len]; i += n_len
        m_len = blob[i]; i += 1
        mac = blob[i:i + m_len]; i += m_len
        cipher = blob[i:]
        clear = ChaCha20Poly1305(chat_key).decrypt(nonce, cipher + mac, None)
        return clear.decode("utf-8")
    except Exception:
        # A wrong key, a truncated row, a voice note, a message from before
        # this scheme — all just "cannot read", which the caller treats as
        # "cannot check" rather than as a reason to reject.
        return None
