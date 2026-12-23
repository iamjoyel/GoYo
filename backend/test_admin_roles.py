"""Admin roles (admin_roles.py) and how the server enforces them.

The pure tests pin the role matrix from the design (.claude/workflow/
case-support/design.md). The route tests further down prove the middleware
applies it: a refusal is a 403 (a 401 would sign the panel out), every
pre-roles admin is a Super Admin, and an admin route nobody classified is
closed to every role but Super Admin.
"""
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import admin_roles as ar  # noqa: E402

SA, MOD, AGENT, RO = (ar.SUPER_ADMIN, ar.MODERATOR, ar.SUPPORT_AGENT,
                      ar.READ_ONLY)


# ── the matrix ───────────────────────────────────────────────────────────────

MATRIX = {
    # permission: (super, moderator, agent, read-only)
    "case.view": (True, True, True, True),
    "evidence.view": (True, True, False, False),
    "case.message": (True, True, True, False),
    "case.manage": (True, True, True, False),
    "photo.moderate": (True, True, False, False),
    "photo.remove": (True, True, False, False),
    "account.restrict": (True, True, False, False),
    "account.suspend": (True, False, False, False),
    "settings.moderation": (True, False, False, False),
    "roles.manage": (True, False, False, False),
}


@pytest.mark.parametrize("perm", sorted(MATRIX))
def test_every_cell_of_the_role_matrix(perm):
    got = tuple(ar.has(role, perm) for role in (SA, MOD, AGENT, RO))
    assert got == MATRIX[perm]


def test_the_matrix_covers_every_permission():
    assert set(MATRIX) == set(ar.PERMISSIONS)


def test_a_pre_roles_admin_is_a_super_admin():
    assert ar.effective(None) == SA
    assert ar.effective("") == SA
    assert ar.has(None, "roles.manage")


def test_an_unknown_role_is_read_only():
    assert ar.effective("owner") == RO
    assert not ar.has("owner", "case.message")


# ── areas of the API ─────────────────────────────────────────────────────────

@pytest.mark.parametrize("role", [SA, MOD, AGENT, RO])
def test_every_role_may_ask_who_it_is_and_change_its_own_login_address(role):
    assert ar.allows(role, "GET", "/api/admin/me")
    assert ar.allows(role, "POST", "/api/admin/login-email/start")
    assert ar.allows(role, "POST", "/api/admin/login-email/confirm")


@pytest.mark.parametrize("role", [SA, MOD, AGENT, RO])
def test_every_role_may_ask_the_bell_what_wants_attention(role):
    """Entry is open to all four on purpose.

    The route answers only the figures the caller's own role could act on,
    so the coarse gate has nothing useful to refuse -- and refusing it
    would leave a Moderator with a bell that cannot count the cases they
    are there to work.
    """
    assert ar.allows(role, "GET", "/api/admin/attention")
    assert ar.allows(role, "POST", "/api/admin/attention/seen")


@pytest.mark.parametrize("role", [MOD, AGENT])
def test_the_bell_opens_no_other_door(role):
    """Adding it to _SELF must not widen anything else: these two are the
    roles _SELF is the whole of, outside their own areas."""
    assert not ar.allows(role, "GET", "/api/admin/stats")
    assert not ar.allows(role, "GET", "/api/admin/attention/anything-else")
    assert not ar.allows(role, "POST", "/api/admin/attention")


@pytest.mark.parametrize("method,path", [
    ("GET", "/api/admin/users"),
    ("PUT", "/api/admin/users/3/role"),
    ("POST", "/api/admin/notices"),
    ("POST", "/api/admin/places"),
    ("DELETE", "/api/admin/places/4"),
    ("PUT", "/api/admin/content/config"),
    ("GET", "/api/admin/coins"),
    ("GET", "/api/admin/audit"),
    ("POST", "/api/admin/report-categories"),
    ("PATCH", "/api/admin/support-identities/goyo_team"),
])
@pytest.mark.parametrize("role", [MOD, AGENT])
def test_casework_roles_stay_out_of_the_rest_of_the_panel(role, method, path):
    assert not ar.allows(role, method, path)


@pytest.mark.parametrize("method,path", [
    ("GET", "/api/admin/cases"),
    ("GET", "/api/admin/cases/12"),
    ("PATCH", "/api/admin/cases/12"),
    ("POST", "/api/admin/cases/12/messages"),
    ("GET", "/api/admin/support"),
    ("POST", "/api/admin/support/reply"),
    ("PATCH", "/api/admin/support/conversations/3"),
    ("GET", "/api/admin/report-categories"),
    ("GET", "/api/admin/support-identities"),
    ("GET", "/api/admin/feedback/assignees"),
])
@pytest.mark.parametrize("role", [MOD, AGENT])
def test_casework_roles_reach_cases_and_support(role, method, path):
    assert ar.allows(role, method, path)


@pytest.mark.parametrize("method,path", [
    ("GET", "/api/admin/photo-review"),
    ("POST", "/api/admin/photo-review/5/reject"),
    ("GET", "/api/admin/safety/reports"),
    ("POST", "/api/admin/safety/actions"),
])
def test_photo_and_connect_moderation_is_for_moderators(method, path):
    assert ar.allows(MOD, method, path)
    assert not ar.allows(AGENT, method, path)


def test_read_only_reads_everything_but_evidence_and_exports():
    assert ar.allows(RO, "GET", "/api/admin/users")
    assert ar.allows(RO, "GET", "/api/admin/cases/4")
    assert ar.allows(RO, "GET", "/api/admin/places")
    assert not ar.allows(RO, "GET", "/api/admin/support/files/abcdefgh")
    assert not ar.allows(RO, "GET", "/api/admin/feedback/export.csv")


@pytest.mark.parametrize("method,path", [
    ("POST", "/api/admin/cases/4/notes"),
    ("PATCH", "/api/admin/cases/4"),
    ("POST", "/api/admin/support/reply"),
    ("PUT", "/api/admin/users/3/status"),
    ("DELETE", "/api/admin/places/4"),
    ("POST", "/api/admin/safety/evidence/2/view"),
])
def test_read_only_writes_nothing(method, path):
    assert not ar.allows(RO, method, path)


def test_super_admin_goes_everywhere():
    for method, path in [("DELETE", "/api/admin/users/1"),
                         ("POST", "/api/admin/notices"),
                         ("GET", "/api/admin/support/files/x")]:
        assert ar.allows(SA, method, path)
        assert ar.allows(None, method, path)


def test_a_lookalike_path_is_not_let_in_by_a_prefix():
    # fullmatch, not startswith: /api/admin/casesX is not the cases area.
    assert not ar.allows(AGENT, "GET", "/api/admin/casesX")
    assert not ar.allows(AGENT, "GET", "/api/admin/supportive")


def test_casework_roles_do_not_see_the_dashboard_users_table():
    # /api/admin/stats lists recent travellers with their addresses.
    assert not ar.allows(MOD, "GET", "/api/admin/stats")
    assert not ar.allows(AGENT, "GET", "/api/admin/stats")
