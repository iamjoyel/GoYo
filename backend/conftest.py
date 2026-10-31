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
