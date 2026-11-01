"""A tester's words cannot become a spreadsheet formula.

Security audit 2026-10-31, finding 14. The feedback export wrote tester text straight
into the CSV, and POST /api/app/feedback is open to anyone. A cell that opens with `=`,
`+`, `-` or `@` (or a tab or carriage return) is run as a formula when an admin opens the
file in Excel or Sheets: HYPERLINK to a tracking address, or on older Excel a DDE command.
Every cell that opens like that now gets a leading apostrophe, which a spreadsheet shows
as plain text and does not run.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import csv
import io
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_feedback_export_safety.db")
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

ADMIN = "boss@example.com"

# What opens a formula in a spreadsheet (OWASP's list): the four signs, and a tab or a
# carriage return in front of one.
FORMULA_OPENERS = [
    '=HYPERLINK("http://tracker.example/?x","click")',
    "+1+1",
    "-2+3",
    "@SUM(A1:A9)",
    "\t=1+1",
    "\r=1+1",
]


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    db.query(main.AppFeedback).delete()
    db.query(main.User).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    db = main.SessionLocal()
    db.add(main.User(user_name="boss", email=ADMIN, password="x", role="Admin",
                     status="Active", joined="2026-01-01"))
    db.commit()
    db.close()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _headers():
    return {"Authorization": "Bearer "
            + main.create_session_token(ADMIN, amr="otp")}


def _feedback(**fields):
    base = dict(install_id="install-1", user_email=None, kind="bug",
                text="it broke", screen="Explore", app_version="1.0.0+46",
                platform="android", os_version="14", device_model="Pixel",
                created_at="2026-11-01T10:00:00", status="New")
    base.update(fields)
    db = main.SessionLocal()
    try:
        row = main.AppFeedback(**base)
        db.add(row)
        db.commit()
    finally:
        db.close()


def _export():
    res = client.get("/api/admin/feedback/export.csv", headers=_headers())
    assert res.status_code == 200, res.text
    rows = list(csv.reader(io.StringIO(res.text, newline="")))
    header, body = rows[0], rows[1:]
    return header, [dict(zip(header, row)) for row in body]


@pytest.mark.parametrize("opener", FORMULA_OPENERS)
def test_a_tester_message_that_opens_like_a_formula_is_defused(opener):
    _feedback(text=opener)
    _, rows = _export()
    assert len(rows) == 1
    assert rows[0]["text"] == "'" + opener


@pytest.mark.parametrize("column,field", [
    ("screen", "screen"), ("app_version", "app_version"), ("platform", "platform"),
    ("os_version", "os_version"), ("device_model", "device_model"),
    ("install_id", "install_id"), ("admin_note", "admin_note"),
    ("fixed_in", "fixed_in"), ("resolution", "resolution"),
])
def test_every_text_column_is_defused_not_just_the_message(column, field):
    # The device model and the install id come straight from an open endpoint too.
    _feedback(**{field: '=cmd|" /C calc"!A0'})
    _, rows = _export()
    assert rows[0][column] == "'" + '=cmd|" /C calc"!A0'


def test_ordinary_text_and_numbers_are_left_exactly_as_they_were():
    _feedback(text="The map froze on the Edinburgh trip",
              device_model="Pixel 8", screen="Explore", os_version="14",
              app_version="1.0.0+46", admin_note="2026-11-01 called back")
    _, rows = _export()
    row = rows[0]
    assert row["text"] == "The map froze on the Edinburgh trip"
    assert row["device_model"] == "Pixel 8"
    assert row["app_version"] == "1.0.0+46"
    assert row["admin_note"] == "2026-11-01 called back"
    assert row["id"].isdigit()                 # a number is not a string to defuse
    assert row["created_at"] == "2026-11-01T10:00:00"


def test_text_that_only_contains_a_formula_sign_later_is_untouched():
    _feedback(text="1+1=2 and a-b and me@example.com")
    _, rows = _export()
    assert rows[0]["text"] == "1+1=2 and a-b and me@example.com"


def test_the_header_row_is_not_touched():
    header, _ = _export()
    assert header == list(main._FEEDBACK_EXPORT_COLUMNS)
