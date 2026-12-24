"""Admin roles, enforced by the server (AccessGuardMiddleware + require_perm).

The matrix itself is pinned in test_admin_roles.py. These tests prove the
server applies it:
- every admin from before roles is a Super Admin;
- a refusal is a 403, never a 401, which would sign the panel out;
- every refusal is audited;
- only a Super Admin hands out roles, and the last one can't be demoted;
- every admin route a non-super role can write to declares require_perm.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_role_routes.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _var in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
             "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
             "GOYO_R2_PUBLIC_BASE", "GOYO_RESEND_API_KEY"):
    os.environ[_var] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
import admin_roles  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


SUPER = "roles_super@x.com"       # admin_role NULL: from before roles
MOD = "roles_mod@x.com"
AGENT = "roles_agent@x.com"
RO = "roles_ro@x.com"
TRAVELLER = "roles_traveller@x.com"


@pytest.fixture(autouse=True)
def _accounts():
    db = main.SessionLocal()
    db.query(main.AuditLog).delete()
    db.query(main.User).filter(main.User.email.like("roles_%")).delete(
        synchronize_session=False)
    for email, role, admin_role in [
            (SUPER, "Admin", None), (MOD, "Admin", "moderator"),
            (AGENT, "Admin", "support_agent"), (RO, "Admin", "read_only"),
            (TRAVELLER, "User", None)]:
        db.add(main.User(user_name=email.split("@")[0], email=email,
                         password="x", role=role, status="Active",
                         joined="2026-01-01", admin_role=admin_role))
    # Other suites' admins stay in the shared CI database, and with a NULL
    # role each counts as a Super Admin. Set them aside for the test, so the
    # "last Super Admin" rules see only these accounts, then put them back.
    others = {u.id: u.admin_role for u in db.query(main.User).filter(
        main.User.role == "Admin", ~main.User.email.like("roles_%"))}
    for uid in others:
        db.query(main.User).filter(main.User.id == uid).update(
            {main.User.admin_role: "read_only"})
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    yield
    db = main.SessionLocal()
    for uid, role in others.items():
        db.query(main.User).filter(main.User.id == uid).update(
            {main.User.admin_role: role})
    db.commit()
    db.close()


def _h(email):
    return {"Authorization":
            f"Bearer {main.create_session_token(email, amr='otp')}"}


def _id(email):
    db = main.SessionLocal()
    try:
        return db.query(main.User).filter(main.User.email == email).first().id
    finally:
        db.close()


def _audits(action):
    db = main.SessionLocal()
    try:
        return [(a.actor, a.target) for a in db.query(main.AuditLog)
                .filter(main.AuditLog.action == action).all()]
    finally:
        db.close()


# ── the guard ────────────────────────────────────────────────────────────────

def test_an_admin_from_before_roles_keeps_full_access():
    assert client.get("/api/admin/users", headers=_h(SUPER)).status_code == 200
    r = client.put(f"/api/admin/users/{_id(TRAVELLER)}/status",
                   json={"status": "Active"}, headers=_h(SUPER))
    assert r.status_code == 200, r.text


def test_read_only_reads_but_a_write_is_a_403_not_a_401():
    assert client.get("/api/admin/users", headers=_h(RO)).status_code == 200
    r = client.put(f"/api/admin/users/{_id(TRAVELLER)}/status",
                   json={"status": "Suspended"}, headers=_h(RO))
    assert r.status_code == 403
    assert r.json()["detail"] == "Your admin role can't do this"
    db = main.SessionLocal()
    try:
        assert db.query(main.User).filter(
            main.User.email == TRAVELLER).first().status == "Active"
    finally:
        db.close()


def test_a_refusal_is_audited():
    client.get("/api/admin/users", headers=_h(MOD))
    assert (MOD, "/api/admin/users") in _audits("admin_permission_denied")


def test_a_moderator_works_cases_and_support_but_not_users():
    assert client.get("/api/admin/users", headers=_h(MOD)).status_code == 403
    assert client.get("/api/admin/support", headers=_h(MOD)).status_code == 200
    assert client.get("/api/admin/photo-review",
                      headers=_h(MOD)).status_code == 200


def test_a_support_agent_stays_out_of_photo_review():
    assert client.get("/api/admin/photo-review",
                      headers=_h(AGENT)).status_code == 403
    assert client.get("/api/admin/support", headers=_h(AGENT)).status_code == 200


def test_a_traveller_is_still_a_401():
    r = client.get("/api/admin/support", headers=_h(TRAVELLER))
    assert r.status_code == 401


def test_only_a_super_admin_may_suspend_from_safety_actions():
    body = {"subject_email": TRAVELLER, "kind": "suspended",
            "reason": "Repeated abuse of other travellers."}
    r = client.post("/api/admin/safety/actions", json=body, headers=_h(MOD))
    assert r.status_code == 403
    body["kind"] = "warning"
    r = client.post("/api/admin/safety/actions", json=body, headers=_h(MOD))
    assert r.status_code == 200, r.text
    warning = r.json()["action"]["id"]
    r = client.post(f"/api/admin/safety/actions/{warning}/revoke",
                    json={"reason": "Issued by mistake"}, headers=_h(MOD))
    assert r.status_code == 200, r.text


def _action_rows(action_id):
    db = main.SessionLocal()
    try:
        return db.get(main.ModerationAction, action_id)
    finally:
        db.close()


def test_only_a_super_admin_may_lift_a_suspension():
    """Suspending is the Super Admin's alone, so lifting one is too: a
    Moderator can neither revoke it nor decide its appeal."""
    body = {"subject_email": TRAVELLER, "kind": "suspended",
            "reason": "Repeated abuse of other travellers."}
    r = client.post("/api/admin/safety/actions", json=body, headers=_h(SUPER))
    assert r.status_code == 200, r.text
    action_id = r.json()["action"]["id"]
    db = main.SessionLocal()
    try:
        appeal = main.ModerationAppeal(action_id=action_id,
                                       user_email=TRAVELLER, text="Please",
                                       status="Open",
                                       created_at=main._iso_now())
        db.add(appeal)
        db.commit()
        appeal_id = appeal.id
    finally:
        db.close()
    try:
        for status in ("Overturned", "Upheld"):
            r = client.patch(f"/api/admin/safety/appeals/{appeal_id}",
                             json={"status": status, "decision_note": "Seen"},
                             headers=_h(MOD))
            assert r.status_code == 403, status
        r = client.post(f"/api/admin/safety/actions/{action_id}/revoke",
                        json={"reason": "Lifted"}, headers=_h(MOD))
        assert r.status_code == 403
        assert _action_rows(action_id).revoked_at is None
        r = client.patch(f"/api/admin/safety/appeals/{appeal_id}",
                         json={"status": "Overturned",
                               "decision_note": "Lifted on appeal"},
                         headers=_h(SUPER))
        assert r.status_code == 200, r.text
        assert _action_rows(action_id).revoked_at is not None
    finally:
        db = main.SessionLocal()
        db.query(main.ModerationAppeal).filter(
            main.ModerationAppeal.action_id == action_id).delete()
        db.query(main.ModerationAction).filter(
            main.ModerationAction.id == action_id).delete()
        db.commit()
        db.close()


GROUP_ACTIONS = ("reset-name", "reset-photo", "close")


@pytest.fixture
def _reported_group():
    """(a group's id, the id of a report about it), and nobody in the group."""
    db = main.SessionLocal()
    group = main.ConnectGroup(ref="roles-group", name="Bad taste",
                              created_at=main._now_str())
    db.add(group)
    db.flush()
    report = main.SafetyReport(source="connect", reporter_email=TRAVELLER,
                               reason="spam", status="Open",
                               group_id=group.id, created_at=main._iso_now())
    db.add(report)
    db.commit()
    ids = group.id, report.id
    yield ids
    db.rollback()
    for column in (main.ConnectGroupMessage.group_id, main.ConnectGroup.id,
                   main.SafetyReport.group_id):
        db.query(column.class_).filter(column == ids[0]).delete()
    db.commit()
    db.close()


@pytest.mark.parametrize("email", [AGENT, RO, TRAVELLER, None])
def test_acting_on_a_group_is_not_for(email, _reported_group):
    group, report = _reported_group
    for action in GROUP_ACTIONS:
        r = client.post(f"/api/admin/safety/groups/{group}/{action}",
                        json={"report_id": report,
                              "reason": "The name insults people."},
                        headers=_h(email) if email else {})
        assert r.status_code == (403 if email in (AGENT, RO) else 401)
    db = main.SessionLocal()
    try:
        row = db.get(main.ConnectGroup, group)
        assert (row.name, row.closed_at) == ("Bad taste", None)
        assert db.query(main.ConnectGroupMessage).filter_by(
            group_id=group).count() == 0
    finally:
        db.close()
    for action in ("group_name_reset", "group_photo_reset", "group_close"):
        assert _audits(action) == []


def test_the_words_of_a_group_are_for_whoever_may_view_evidence(
        _reported_group):
    """Its name or photo can be the very thing reported, and that is read with a
    reason and an audit row, by those who may."""
    group, report = _reported_group
    db = main.SessionLocal()
    try:
        db.get(main.ConnectGroup, group).photo_url = "/uploads/rude.jpg"
        db.commit()
    finally:
        db.close()
    for email, name, photo in ((MOD, "Bad taste", "/uploads/rude.jpg"),
                               (SUPER, "Bad taste", "/uploads/rude.jpg"),
                               (RO, None, None)):
        r = client.get(f"/api/admin/safety/reports/{report}", headers=_h(email))
        assert r.status_code == 200, r.text
        assert r.json()["group"] == {
            "name": name, "photo_url": photo, "people": 0, "closed": False,
            "erased": False}


@pytest.mark.parametrize("email", [MOD, SUPER])
def test_a_moderator_may_act_on_a_group(email, _reported_group):
    group, report = _reported_group
    for action, audited in (("reset-name", "group_name_reset"),
                            ("close", "group_close")):
        r = client.post(f"/api/admin/safety/groups/{group}/{action}",
                        json={"report_id": report,
                              "reason": "The name insults people."},
                        headers=_h(email))
        assert r.status_code == 200, r.text
        assert _audits(audited) == [(email, f"group:{group}")]


def test_acting_on_a_group_takes_the_permission_to_restrict():
    """The area is open to moderators alone today; the route has to say so for
    itself, in case another role is let in to read the queue."""
    found = {path.rsplit("/", 1)[-1]: _declared_perms(route)
             for method, path, route in _admin_routes()
             if "/safety/groups/" in path}
    assert found == dict.fromkeys(GROUP_ACTIONS, {"account.restrict"})


# ── who am I ─────────────────────────────────────────────────────────────────

def test_me_reports_the_effective_role_and_its_permissions():
    me = client.get("/api/admin/me", headers=_h(SUPER)).json()
    assert me["admin_role"] == "super_admin"
    assert "roles.manage" in me["permissions"]
    me = client.get("/api/admin/me", headers=_h(AGENT)).json()
    assert me["admin_role"] == "support_agent"
    assert me["permissions"] == sorted(admin_roles.PERMS["support_agent"])
    assert me["email"] == AGENT


def test_the_users_list_carries_each_admins_role():
    rows = {r["email"]: r for r in
            client.get("/api/admin/users", headers=_h(SUPER)).json()}
    assert rows[MOD]["admin_role"] == "moderator"
    assert rows[SUPER]["admin_role"] is None


# ── giving roles ─────────────────────────────────────────────────────────────

def test_a_super_admin_gives_a_role_and_it_is_audited():
    r = client.put(f"/api/admin/users/{_id(RO)}/admin-role",
                   json={"admin_role": "moderator"}, headers=_h(SUPER))
    assert r.status_code == 200, r.text
    assert r.json()["admin_role"] == "moderator"
    assert (SUPER, RO) in _audits("admin_role_change")
    # In force on the very next request: the guard reads the database.
    assert client.get("/api/admin/photo-review",
                      headers=_h(RO)).status_code == 200


def test_a_moderator_cannot_give_roles():
    r = client.put(f"/api/admin/users/{_id(AGENT)}/admin-role",
                   json={"admin_role": "super_admin"}, headers=_h(MOD))
    assert r.status_code == 403


def test_nobody_changes_their_own_role():
    r = client.put(f"/api/admin/users/{_id(SUPER)}/admin-role",
                   json={"admin_role": "read_only"}, headers=_h(SUPER))
    assert r.status_code == 400


def test_one_super_admin_may_change_another():
    db = main.SessionLocal()
    db.add(main.User(user_name="roles_super2", email="roles_super2@x.com",
                     password="x", role="Admin", status="Active",
                     joined="2026-01-01", admin_role="super_admin"))
    db.commit()
    db.close()
    r = client.put(f"/api/admin/users/{_id(SUPER)}/admin-role",
                   json={"admin_role": "moderator"},
                   headers=_h("roles_super2@x.com"))
    assert r.status_code == 200, r.text
    db = main.SessionLocal()
    try:
        assert main._super_admin_count(db) == 1
    finally:
        db.close()


def test_the_last_super_admin_cannot_stop_being_an_admin():
    # SUPER is the only Super Admin; a Moderator and others remain, so the
    # old "last admin" rule alone would let this through and leave a panel
    # nobody can give roles in.
    r = client.put(f"/api/admin/users/{_id(SUPER)}/role",
                   json={"role": "User"}, headers=_h(SUPER))
    assert r.status_code == 409
    assert "Super Admin" in r.json()["detail"]
    db = main.SessionLocal()
    try:
        assert db.query(main.User).filter(
            main.User.email == SUPER).first().role == "Admin"
    finally:
        db.close()


def test_an_unknown_role_is_refused():
    r = client.put(f"/api/admin/users/{_id(RO)}/admin-role",
                   json={"admin_role": "owner"}, headers=_h(SUPER))
    assert r.status_code == 422


def test_a_role_only_goes_to_an_admin():
    r = client.put(f"/api/admin/users/{_id(TRAVELLER)}/admin-role",
                   json={"admin_role": "moderator"}, headers=_h(SUPER))
    assert r.status_code == 400


def test_promoting_to_admin_starts_as_read_only_and_demoting_clears_it():
    r = client.put(f"/api/admin/users/{_id(TRAVELLER)}/role",
                   json={"role": "Admin"}, headers=_h(SUPER))
    assert r.status_code == 200, r.text
    assert r.json()["admin_role"] == "read_only"
    r = client.put(f"/api/admin/users/{_id(TRAVELLER)}/role",
                   json={"role": "User"}, headers=_h(SUPER))
    assert r.status_code == 200
    assert r.json()["admin_role"] is None


# ── every route is classified ────────────────────────────────────────────────

def _sample(path: str) -> str:
    out = []
    for part in path.split("/"):
        if part.startswith("{") and part.endswith("}"):
            out.append("someone@x.com" if "email" in part else "1")
        else:
            out.append(part)
    return "/".join(out)


def _admin_routes():
    for route in main.app.routes:
        path = getattr(route, "path", "")
        if not path.startswith("/api/admin"):
            continue
        for method in sorted(getattr(route, "methods", None) or ()):
            yield method, path, route


def _declared_perms(route) -> set:
    found = set()
    stack = [route.dependant]
    while stack:
        dep = stack.pop()
        perm = getattr(dep.call, "_goyo_perm", None)
        if perm:
            found.add(perm)
        stack.extend(dep.dependencies)
    return found


# Writes that are only ever about the admin sending them: proving your own
# mailbox, and marking your own bell read. The rule this list encodes is not
# "small" or "harmless" -- it is that the route takes no target. Each of these
# acts on the caller's own row and can reach no other admin, no traveller and
# no content, so there is no permission that would mean anything on it.
# /api/admin/attention/seen takes no request body at all: everything it writes
# is a MAX() the server computed itself.
SELF_SERVICE = {"/api/admin/me", "/api/admin/login-email/start",
                "/api/admin/login-email/verify-current",
                "/api/admin/login-email/confirm",
                "/api/admin/attention/seen"}


@pytest.mark.parametrize("role", ["moderator", "support_agent", "read_only"])
def test_every_write_a_non_super_role_can_reach_declares_a_permission(role):
    missing = []
    for method, path, route in _admin_routes():
        if method in ("GET", "HEAD") or path in SELF_SERVICE:
            continue
        if admin_roles.allows(role, method, _sample(path)):
            if not _declared_perms(route):
                missing.append(f"{method} {path}")
    assert not missing, missing


def test_there_are_admin_routes_to_walk():
    assert sum(1 for _ in _admin_routes()) > 70
