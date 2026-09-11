"""Filtering on the admin audit log (/api/admin/audit and .../audit/actions).

The point of filtering server-side is the `test_finds_a_match_older_than_the_row_limit`
case below. The panel only ever holds the newest page, so a browser-side filter
would answer "no events" for someone whose activity has simply scrolled off --
which, in an audit log, reads as "this person did nothing". That is the wrong
answer to give about a security record, so the property is pinned here.

Same database hazard as the other API test modules: a full-suite run must set
GOYO_DATABASE_URL in the shell before pytest starts.
"""
import os
import sys
from datetime import datetime, timedelta

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_audit_filter.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

_ADMIN_EMAIL = "audit_admin@test.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── Fixtures/helpers ─────────────────────────────────────────────────────────

def _ensure_admin() -> str:
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == _ADMIN_EMAIL).first():
            db.add(main.User(user_name="audit_admin", email=_ADMIN_EMAIL,
                             role="Admin", status="Active"))
            db.commit()
    finally:
        db.close()
    return _ADMIN_EMAIL


def _headers():
    return {"Authorization": f"Bearer {main.create_session_token(_ensure_admin())}"}


def _entry(actor, action, target=None, detail=None, hours_ago=0, severity="info"):
    db = main.SessionLocal()
    try:
        db.add(main.AuditLog(
            created_at=(datetime.now() - timedelta(hours=hours_ago)).isoformat(),
            actor=actor, action=action, target=target, detail=detail,
            ip_address="127.0.0.1", severity=severity))
        db.commit()
    finally:
        db.close()


def _audit(**params):
    res = client.get("/api/admin/audit", params=params, headers=_headers())
    assert res.status_code == 200, res.text
    return res.json()


# ── Tests ────────────────────────────────────────────────────────────────────

def test_action_filter_is_an_exact_match():
    """The dropdown sends an exact action; a prefix must not leak in."""
    _entry("a@test.com", "admin_login")
    _entry("a@test.com", "admin_login_failed")

    rows = _audit(action="admin_login")
    assert rows, "expected at least the seeded row"
    assert {r["action"] for r in rows} == {"admin_login"}


def test_q_matches_actor_target_and_detail():
    _entry("searchable_actor@test.com", "user_role_change")
    _entry("someone@test.com", "user_deleted", target="searchable_target@test.com")
    _entry("someone@test.com", "place_reviewed", detail="searchable detail text")

    for term in ("searchable_actor", "searchable_target", "searchable detail"):
        rows = _audit(q=term)
        assert len(rows) >= 1, f"no match for {term!r}"
        assert all(term.lower() in
                   f"{r['actor']}{r['action']}{r['target'] or ''}{r['detail'] or ''}".lower()
                   for r in rows)


def test_q_is_case_insensitive():
    _entry("MixedCase@Test.com", "admin_login")
    assert _audit(q="mixedcase"), "lowercase search should find a mixed-case actor"
    assert _audit(q="MIXEDCASE"), "uppercase search should find a mixed-case actor"


def test_finds_a_match_older_than_the_row_limit():
    """The whole reason this filter lives on the server.

    One needle is buried under far more rows than the page size. Filtering a
    already-fetched page would miss it and report nothing.
    """
    _entry("needle@test.com", "user_deleted", target="buried", hours_ago=500)
    for i in range(80):
        _entry("noise@test.com", "admin_login", detail=f"noise {i}", hours_ago=i)

    # Confirm the needle really is off the first page.
    page = _audit(limit=20)
    assert all(r["actor"] != "needle@test.com" for r in page)

    found = _audit(limit=20, q="needle@test.com")
    assert len(found) == 1
    assert found[0]["target"] == "buried"


def test_filters_combine():
    _entry("combo@test.com", "admin_login", detail="combo one")
    _entry("combo@test.com", "user_deleted", detail="combo two")

    rows = _audit(q="combo@test.com", action="user_deleted")
    assert len(rows) == 1
    assert rows[0]["detail"] == "combo two"


def test_no_match_returns_an_empty_list_not_an_error():
    """The UI distinguishes "no match" from "nothing logged", so this has to
    come back as a clean empty list rather than a 404."""
    assert _audit(q="definitely-not-in-the-log-anywhere") == []


def test_actions_endpoint_lists_distinct_actions_sorted():
    _entry("x@test.com", "zzz_last_action")
    _entry("x@test.com", "aaa_first_action")
    _entry("x@test.com", "aaa_first_action")   # duplicate

    res = client.get("/api/admin/audit/actions", headers=_headers())
    assert res.status_code == 200, res.text
    actions = res.json()

    assert actions == sorted(actions)
    assert len(actions) == len(set(actions)), "actions must be distinct"
    assert "aaa_first_action" in actions and "zzz_last_action" in actions
    assert all(a for a in actions), "no blank actions"


def test_results_stay_newest_first_when_filtered():
    _entry("order@test.com", "admin_login", detail="older", hours_ago=48)
    _entry("order@test.com", "admin_login", detail="newer", hours_ago=1)

    rows = _audit(q="order@test.com")
    details = [r["detail"] for r in rows]
    assert details.index("newer") < details.index("older")
