"""Admin-panel audit fixes A2, A6 and A8 (2026-11-07), the second batch.

Sibling of test_admin_audit_fixes.py, which holds A3, A4, A5 and A7. A9 lives
in test_admin_otp_login.py, beside the rest of the emailed-code door, and A10
is frontend-only.

* **A2** `GET /api/admin/users` answered with `List[UserSchema]` -- the whole
  profile, home address, phone number, date of birth and gender included --
  for every traveller on the platform, to a table that renders name, email,
  role, status and joined date. The three sibling routes that return the same
  record (create, status, role) did the same. Nothing read those fields; they
  were simply broadcast on every page load.
* **A6** nothing on `/api/admin/*` had a budget of any kind. Two calls there
  are worth one: the feedback CSV export, which can carry
  `FEEDBACK_EXPORT_MAX` rows of tester free-text out in a single request, and
  the notice fan-out, which pushes a notification to every traveller and
  cannot be recalled.
* **A8** `POST /api/admin/upload` -- the one admin route that puts bytes of
  the admin's choosing on a public CDN under a URL that never expires --
  declared no actor and wrote no audit row.

Same shared-database hazard as its sibling: other modules import `main` bare,
so a full-suite run needs GOYO_DATABASE_URL set in the shell before pytest
starts. Nothing here asserts a table-wide absolute, and every test cleans up
the rows it made, because CI runs the whole list against one SQLite file.

**The A6 budgets are process-global and CI runs every module in one process,
against one database, as one seeded admin.** `_ADMIN_BUDGETS` is not reset
between modules, so the 20-per-hour export and 6-per-hour broadcast ceilings
are shared by the whole run. The autouse fixture below clears them before and
after each test here; a test file elsewhere that loops either route past its
ceiling will pass alone and fail only in CI, with a 429 that looks nothing
like the bug. If you add one, call `main._ADMIN_BUDGETS.clear()` in its setup.
"""
import io
import os
import sys

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_audit_fixes_2.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
# main.py calls load_dotenv(); on a developer machine backend/.env holds live
# R2 keys, and the upload tests store a file. Local disk only.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pytest  # noqa: E402

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402

client = TestClient(main.app)

_ADMIN = "zfix2_admin@test.com"
_ADMIN_2 = "zfix2_admin_two@test.com"
_TRAVELLER = "zfix2_traveller@test.com"

# The fields the Users page never shows and the admin API must stop sending.
_PRIVATE = ("address", "phone_no", "dob", "gender")
# What it does show, plus the id its buttons act on. admin_role is the
# admin's panel role (case-support, 2026-12-06), shown and edited on the page.
_SHOWN = {"id", "user_name", "email", "role", "status", "joined",
          "admin_role"}

# Looked up by name so this file still loads, and fails on behaviour rather
# than on import, before the budgets exist.
_EXPORT_BUDGET = getattr(main, "ADMIN_EXPORT_BUDGET", 20)
_BROADCAST_BUDGET = getattr(main, "ADMIN_BROADCAST_BUDGET", 6)
_NOTICE_BUDGET = getattr(main, "ADMIN_NOTICE_BUDGET", 60)


def _admin_headers(email=_ADMIN, name="zfix2admin"):
    """An Active Admin signed in with an emailed code -- what the gate wants."""
    _user(email, name, role="Admin")
    return {"Authorization":
            f"Bearer {main.create_session_token(email, amr='otp')}"}


def _user(email, user_name, role="User", status="Active", **profile):
    db = main.SessionLocal()
    try:
        row = db.query(main.User).filter(main.User.email == email).first()
        if row is None:
            row = main.User(user_name=user_name, email=email, role=role,
                            status=status, joined="Jan 01, 2026")
            db.add(row)
        for key, value in profile.items():
            setattr(row, key, value)
        db.commit()
        return row.id
    finally:
        db.close()


def _drop_users(*emails):
    db = main.SessionLocal()
    try:
        db.query(main.User).filter(main.User.email.in_(emails)).delete(
            synchronize_session=False)
        db.commit()
    finally:
        db.close()


def _audit_rows(action):
    db = main.SessionLocal()
    try:
        return (db.query(main.AuditLog)
                  .filter(main.AuditLog.action == action).all())
    finally:
        db.close()


def _forget_budgets():
    getattr(main, "_ADMIN_BUDGETS", {}).clear()


@pytest.fixture(autouse=True)
def _clean_budgets():
    _forget_budgets()
    yield
    _forget_budgets()


# ── A2 · the admin user payload is what the page shows ───────────────────────

@pytest.fixture
def traveller_with_a_full_profile():
    """A traveller carrying every field the audit found leaking.

    Real values, not NULLs: "the response has no address" proves nothing about
    a row whose address was never set.
    """
    uid = _user(_TRAVELLER, "zfix2traveller",
                address="7 Hidden Lane, Edinburgh", phone_no="+44 7700 900123",
                dob="1994-03-21", gender="female")
    yield uid
    _drop_users(_TRAVELLER)


def test_a2_the_user_list_carries_only_what_the_page_shows(
        traveller_with_a_full_profile):
    r = client.get("/api/admin/users", headers=_admin_headers())
    assert r.status_code == 200, r.text
    rows = r.json()
    assert rows, "the seeded traveller should be in the list"
    for row in rows:
        assert set(row) == _SHOWN, (
            f"unexpected fields in the admin user list: "
            f"{sorted(set(row) - _SHOWN)}")


@pytest.mark.parametrize("page", ["", f"?page=1&q={_TRAVELLER}"])
def test_a2_the_private_profile_fields_are_gone_from_the_list(
        traveller_with_a_full_profile, page):
    r = client.get("/api/admin/users" + page, headers=_admin_headers())
    body = r.text
    assert _TRAVELLER in body
    for field in _PRIVATE:
        assert field not in body, f"{field} still reaches the browser"
    # and the values themselves, in case a field is ever renamed
    assert "Hidden Lane" not in body
    assert "7700 900123" not in body


def test_a2_the_list_still_carries_everything_the_table_renders(
        traveller_with_a_full_profile):
    r = client.get("/api/admin/users", headers=_admin_headers())
    row = next(x for x in r.json() if x["email"] == _TRAVELLER)
    assert row["user_name"] == "zfix2traveller"
    assert row["role"] == "User" and row["status"] == "Active"
    assert row["joined"] == "Jan 01, 2026"
    assert row["id"] == traveller_with_a_full_profile


def test_a2_one_row_without_a_joined_date_does_not_break_the_list():
    """`joined` is nullable, and pydantic rejects None against `str`.

    One such row makes response validation fail for the entire list, so the
    Users page 500s rather than showing a blank cell. The suite found this:
    earlier modules seed users straight into the table without a date.
    """
    undated = "zfix2_undated@test.com"
    _user(undated, "zfix2undated")
    db = main.SessionLocal()
    try:
        db.query(main.User).filter(main.User.email == undated).update(
            {main.User.joined: None}, synchronize_session=False)
        db.commit()
    finally:
        db.close()
    try:
        r = client.get("/api/admin/users", headers=_admin_headers())
        assert r.status_code == 200, r.text
        row = next(x for x in r.json() if x["email"] == undated)
        assert row["joined"] is None
    finally:
        _drop_users(undated)


def test_a2_a_row_with_no_name_does_not_break_the_list():
    """`user_name`, `email`, `role` and `status` are nullable columns too.

    Not reachable through the app -- both insert paths set all four -- but a
    restored dump or a hand-written fix can leave one NULL, and pydantic
    failing on that one row would hide every other account behind a 500.
    """
    nameless = "zfix2_nameless@test.com"
    _user(nameless, "zfix2nameless")
    db = main.SessionLocal()
    try:
        db.query(main.User).filter(main.User.email == nameless).update(
            {main.User.user_name: None}, synchronize_session=False)
        db.commit()
    finally:
        db.close()
    try:
        r = client.get("/api/admin/users", headers=_admin_headers())
        assert r.status_code == 200, r.text
        row = next(x for x in r.json() if x["email"] == nameless)
        assert row["user_name"] == ""
    finally:
        _drop_users(nameless)


def test_a2_creating_a_user_does_not_echo_a_profile():
    created = "zfix2_created@test.com"
    _drop_users(created)
    try:
        r = client.post("/api/admin/users", headers=_admin_headers(),
                        json={"user_name": "zfix2created", "email": created,
                              "password": "a-long-enough-password"})
        assert r.status_code == 200, r.text
        assert set(r.json()) == _SHOWN
    finally:
        _drop_users(created)


def test_a2_a_status_change_does_not_echo_a_profile(
        traveller_with_a_full_profile):
    r = client.put(f"/api/admin/users/{traveller_with_a_full_profile}/status",
                   headers=_admin_headers(), json={"status": "Suspended"})
    assert r.status_code == 200, r.text
    assert set(r.json()) == _SHOWN
    assert r.json()["status"] == "Suspended"


def test_a2_a_role_change_does_not_echo_a_profile(
        traveller_with_a_full_profile):
    r = client.put(f"/api/admin/users/{traveller_with_a_full_profile}/role",
                   headers=_admin_headers(), json={"role": "Host"})
    assert r.status_code == 200, r.text
    assert set(r.json()) == _SHOWN
    assert r.json()["role"] == "Host"


def test_a2_a_traveller_still_sees_their_own_profile(
        traveller_with_a_full_profile):
    """The narrowing is the admin list's, not the app's.

    /api/app/user/{email} is a person reading their own record -- the screen
    those fields exist for. If this ever fails, the fix went too wide.
    """
    token = main.create_session_token(_TRAVELLER)
    r = client.get(f"/api/app/user/{_TRAVELLER}",
                   headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["address"] == "7 Hidden Lane, Edinburgh"
    assert body["phone_no"] == "+44 7700 900123"
    assert body["dob"] == "1994-03-21" and body["gender"] == "female"


# ── A9 · the role route must not mint an admin the gate refuses ─────────────
#
# The emailed-code door now asks for Active, like the gate. The one way left
# to create an administrator who can never sign in was to promote an account
# that is not Active -- which nothing stopped. Found in review of the A9 fix.

@pytest.mark.parametrize("status", ["Pending", "Suspended", "Deleted"])
def test_a9_an_inactive_account_cannot_be_promoted_to_admin(status):
    uid = _user(_TRAVELLER, "zfix2traveller", status=status)
    try:
        r = client.put(f"/api/admin/users/{uid}/role",
                       headers=_admin_headers(), json={"role": "Admin"})
        assert r.status_code == 400, r.text
        assert status in r.json()["detail"]
        db = main.SessionLocal()
        try:
            assert db.get(main.User, uid).role == "User"
        finally:
            db.close()
    finally:
        _drop_users(_TRAVELLER)


def test_a9_an_active_account_is_still_promotable():
    uid = _user(_TRAVELLER, "zfix2traveller")
    try:
        r = client.put(f"/api/admin/users/{uid}/role",
                       headers=_admin_headers(), json={"role": "Admin"})
        assert r.status_code == 200, r.text
        assert r.json()["role"] == "Admin"
    finally:
        _drop_users(_TRAVELLER)


def test_a9_demoting_an_inactive_admin_is_still_allowed():
    """The guard is about *becoming* an admin, not about ceasing to be one."""
    _user(_ADMIN_2, "zfix2admintwo", role="Admin")
    uid = _user(_ADMIN_2, "zfix2admintwo", role="Admin", status="Suspended")
    try:
        r = client.put(f"/api/admin/users/{uid}/role",
                       headers=_admin_headers(), json={"role": "User"})
        assert r.status_code == 200, r.text
        assert r.json()["role"] == "User"
    finally:
        _drop_users(_ADMIN_2)


# ── A8 · an upload leaves a record ───────────────────────────────────────────

def _png_bytes():
    buf = io.BytesIO()
    Image.new("RGB", (8, 8), (12, 90, 80)).save(buf, format="PNG")
    return buf.getvalue()


def _forget_uploads(url):
    """Delete what save_upload_image wrote to local disk."""
    if url and url.startswith("/uploads/"):
        try:
            os.remove(os.path.join("uploads", url.rsplit("/", 1)[-1]))
        except (FileNotFoundError, PermissionError, OSError):
            pass


def test_a8_an_admin_upload_is_audited():
    before = len(_audit_rows("admin_upload"))
    r = client.post("/api/admin/upload", headers=_admin_headers(),
                    files={"file": ("photo.png", _png_bytes(), "image/png")})
    assert r.status_code == 200, r.text
    url = r.json()["url"]
    try:
        rows = _audit_rows("admin_upload")
        assert len(rows) == before + 1, "an upload must leave exactly one row"
        row = rows[-1]
        assert row.actor == _ADMIN, "the row must name who uploaded it"
        assert row.target == url, "the row must name what was stored"
    finally:
        _forget_uploads(url)


def test_a8_the_upload_response_is_unchanged():
    r = client.post("/api/admin/upload", headers=_admin_headers(),
                    files={"file": ("photo.png", _png_bytes(), "image/png")})
    assert r.status_code == 200, r.text
    body = r.json()
    assert set(body) == {"url"}
    assert body["url"].startswith("/uploads/")
    _forget_uploads(body["url"])


def test_a8_an_upload_still_needs_an_admin():
    r = client.post("/api/admin/upload",
                    files={"file": ("photo.png", _png_bytes(), "image/png")})
    assert r.status_code == 401, r.text


# ── A6 · a budget on the two admin calls that are expensive or final ─────────

def _export():
    return client.get("/api/admin/feedback/export.csv",
                      headers=_admin_headers())


def test_a6_the_export_budget_lets_ordinary_use_through():
    for n in range(_EXPORT_BUDGET):
        assert _export().status_code == 200, f"export {n + 1} was refused"


def test_a6_the_export_budget_stops_a_bulk_pull():
    for _ in range(_EXPORT_BUDGET):
        _export()
    r = _export()
    assert r.status_code == 429, r.text
    assert "export" in r.json()["detail"].lower()


def test_a6_a_refused_export_does_not_claim_one_happened():
    """The audit row says an admin took the table. A 429 took nothing."""
    for _ in range(_EXPORT_BUDGET):
        _export()
    before = len(_audit_rows("feedback_export"))
    assert _export().status_code == 429
    assert len(_audit_rows("feedback_export")) == before


def test_a6_one_admins_budget_is_not_anothers():
    for _ in range(_EXPORT_BUDGET):
        _export()
    assert _export().status_code == 429
    other = _admin_headers(_ADMIN_2, "zfix2admintwo")
    try:
        r = client.get("/api/admin/feedback/export.csv", headers=other)
        assert r.status_code == 200, r.text
    finally:
        _drop_users(_ADMIN_2)


def test_a6_the_budget_comes_back_when_the_window_passes():
    for _ in range(_EXPORT_BUDGET):
        _export()
    assert _export().status_code == 429
    # Age every recorded hit past the window rather than sleeping an hour.
    window = getattr(main, "ADMIN_EXPORT_WINDOW_S", 3600.0)
    for key, hits in main._ADMIN_BUDGETS.items():
        main._ADMIN_BUDGETS[key] = [t - window - 1 for t in hits]
    assert _export().status_code == 200


@pytest.fixture
def one_traveller_to_notify():
    _user(_TRAVELLER, "zfix2traveller")
    yield
    db = main.SessionLocal()
    try:
        db.query(main.ConnectNotification).filter(
            main.ConnectNotification.user_email == _TRAVELLER).delete(
                synchronize_session=False)
        db.commit()
    finally:
        db.close()
    _drop_users(_TRAVELLER)


def _broadcast(n):
    return client.post("/api/admin/notices", headers=_admin_headers(),
                       json={"title": f"Notice {n}", "body": "hello"})


def test_a6_a_handful_of_broadcasts_still_go_out(one_traveller_to_notify):
    for n in range(_BROADCAST_BUDGET):
        assert _broadcast(n).status_code == 200, f"broadcast {n + 1} refused"


def test_a6_a_broadcast_loop_is_stopped(one_traveller_to_notify):
    for n in range(_BROADCAST_BUDGET):
        _broadcast(n)
    r = _broadcast(99)
    assert r.status_code == 429, r.text


def test_a6_a_refused_broadcast_notifies_nobody(one_traveller_to_notify):
    for n in range(_BROADCAST_BUDGET):
        _broadcast(n)
    db = main.SessionLocal()
    try:
        before = db.query(main.ConnectNotification).filter(
            main.ConnectNotification.user_email == _TRAVELLER).count()
    finally:
        db.close()
    assert _broadcast(99).status_code == 429
    db = main.SessionLocal()
    try:
        after = db.query(main.ConnectNotification).filter(
            main.ConnectNotification.user_email == _TRAVELLER).count()
    finally:
        db.close()
    assert after == before, "a refused broadcast must send nothing"


def test_a6_one_person_at_a_time_has_a_wider_budget(one_traveller_to_notify):
    """Answering ten people individually is support work, not a fan-out."""
    assert _BROADCAST_BUDGET < _NOTICE_BUDGET
    for n in range(_BROADCAST_BUDGET + 2):
        r = client.post("/api/admin/notices", headers=_admin_headers(),
                        json={"title": f"Hello {n}", "body": "hi",
                              "email": _TRAVELLER})
        assert r.status_code == 200, r.text
