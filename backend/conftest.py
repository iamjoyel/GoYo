"""Per-test reset of the in-memory rationing state in main.py.

main.py keeps its rate-limit windows (`_RATE_STORES`) and its audit-row dedup
windows (`_AUDIT_SEEN`, `_AUDIT_TOTAL`) in module-level dicts, one set per process.
Left alone, a test that spends a budget -- or merely triggers the first audit row of
its kind -- changes what the next test sees, whichever file it is in, because the
whole suite shares one process (and, in CI, one database).

This imports nothing at load. Importing `main` here would run it BEFORE each test
file points GOYO_DATABASE_URL at its own scratch database (see test_app_security.py),
so the fixture looks `main` up only if a test file has already imported it.
"""
import sys
from concurrent.futures import Future

import pytest


def _reset():
    main = sys.modules.get("main")
    if main is None:
        return
    for store in getattr(main, "_RATE_STORES", {}).values():
        store.clear()
    getattr(main, "_AUDIT_SEEN", {}).clear()
    getattr(main, "_AUDIT_TOTAL", {}).clear()


@pytest.fixture(autouse=True)
def _fresh_rationing_state():
    _reset()
    yield
    _reset()


_SAFE_SCORES = {"drawings": 0.0, "hentai": 0.0, "neutral": 1.0, "porn": 0.0,
                "sexy": 0.0}


@pytest.fixture(autouse=True)
def _photo_check_says_safe(request):
    """The photo safety check (image_safety) answers "safe" in every test that
    does not ask for it. The suites upload flat single-colour JPEGs, and what
    a real classifier makes of a flat colour is not what they test. A test of
    the check itself takes `real_photo_check`, or scripts `image_safety.check`.

    Its own MonkeyPatch, not the shared `monkeypatch` fixture: requesting that
    here would set it up before every file's own fixtures and so undo it after
    them, and a file that patches the database down (test_session_fail_closed)
    would then run its clean-up against the patched-down database."""
    mod = sys.modules.get("image_safety")
    patch = pytest.MonkeyPatch()
    if mod is not None and "real_photo_check" not in request.fixturenames:
        patch.setattr(mod, "check",
                      lambda img: (mod.SAFE, dict(_SAFE_SCORES)))
    yield
    patch.undo()


class _AtOnce:
    """Stands in for a pool of threads: the call is made before submit returns."""

    def submit(self, call, *args):
        done = Future()
        done.set_result(call(*args))
        return done

    def shutdown(self, **_):
        """An app that is started and stopped within one test stops its pools."""


@pytest.fixture(autouse=True)
def _groups_are_told_at_once():
    """In production a group's people are told of a change after the answer has
    gone out, on _GROUP_NOTICE_POOLS. In a test that would be a race with its
    own assertions and with the next test's database, so it happens within the
    request. A test of the pools themselves puts real ones back."""
    main = sys.modules.get("main")
    patch = pytest.MonkeyPatch()
    if main is not None:
        patch.setattr(main, "_GROUP_NOTICE_POOLS", [_AtOnce()])
    yield
    patch.undo()


@pytest.fixture
def real_photo_check():
    """The real model, unstubbed (see _photo_check_says_safe)."""
    return sys.modules["image_safety"]


@pytest.fixture
def legacy_case_twins():
    """For a test that needs a LEGACY case pair: two users rows whose addresses
    differ only by case, which ux_users_email_lower now refuses. Production
    held none (case_collision_check.py, 2026-11-25), but the code must stay
    right if one is ever found, so the tests that prove that still build one.

    The index is dropped for the test. Afterwards every twin but the oldest
    gets an address of its own (its rows stay with its id) and the index goes
    back, so the database every later test file shares keeps it."""
    from sqlalchemy import text
    main = sys.modules["main"]
    with main.engine.connect() as conn:
        conn.execute(text(f"DROP INDEX IF EXISTS {main.USERS_EMAIL_INDEX}"))
        conn.commit()
    yield
    with main.engine.connect() as conn:
        twins = conn.execute(text(
            "SELECT id FROM users u WHERE EXISTS (SELECT 1 FROM users o "
            "WHERE lower(trim(o.email)) = lower(trim(u.email)) AND o.id < u.id)"
        )).fetchall()
        for (uid,) in twins:
            conn.execute(text("UPDATE users SET email = :e WHERE id = :i"),
                         {"e": f"twin-{uid}@retired.test", "i": uid})
        conn.commit()
        assert main._create_users_email_index(conn), "a pair outlived its test"
    main._TOKEN_VERSIONS.clear()
