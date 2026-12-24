"""Admin roles: who may do what in the admin panel.

Pure and import-free on purpose, so the whole matrix can be tested without a
database. Enforced on the server in two layers:

1. AccessGuardMiddleware asks `allows(role, method, path)` for every
   /api/admin request, after it has proven an Active Admin signed in with an
   emailed code. It is coarse: which areas of the API a role may enter at all.
   Anything not matched for a non-super role is refused (403), so a route
   nobody classified is closed, never open.
2. Routes inside those areas declare `require_perm(...)` (main.py) for the
   finer rule, e.g. a Support Agent may open a case but not remove its photo.

`users.admin_role` is NULL for every admin that existed before roles: they are
Super Admins, so introducing roles locked nobody out. A value this module does
not know is treated as Read-only, the least it can be.
"""
import re

SUPER_ADMIN = "super_admin"
MODERATOR = "moderator"
SUPPORT_AGENT = "support_agent"
READ_ONLY = "read_only"

ADMIN_ROLES = (SUPER_ADMIN, MODERATOR, SUPPORT_AGENT, READ_ONLY)

ROLE_LABELS = {
    SUPER_ADMIN: "Super Admin",
    MODERATOR: "Moderator",
    SUPPORT_AGENT: "Support Agent",
    READ_ONLY: "Read-only Admin",
}

# What each permission lets an admin do.
#   case.view            open cases and support conversations
#   case.manage          status, priority, assignee, duplicates
#   case.message         message travellers, internal notes, attach files
#   evidence.view        open the images travellers sent as evidence
#   photo.moderate       keep, hide or restore a reported photo
#   photo.remove         delete a reported photo for good
#   account.restrict     warnings, upload and Connect restrictions
#   account.suspend      suspend an account
#   settings.moderation  report categories and support sender names
#   roles.manage         give admins their roles
PERMISSIONS = (
    "case.view", "case.manage", "case.message", "evidence.view",
    "photo.moderate", "photo.remove", "account.restrict", "account.suspend",
    "settings.moderation", "roles.manage",
)

PERMS = {
    SUPER_ADMIN: frozenset(PERMISSIONS),
    MODERATOR: frozenset({
        "case.view", "case.manage", "case.message", "evidence.view",
        "photo.moderate", "photo.remove", "account.restrict",
    }),
    SUPPORT_AGENT: frozenset({"case.view", "case.manage", "case.message"}),
    READ_ONLY: frozenset({"case.view"}),
}


def effective(role) -> str:
    """The role an admin acts with: NULL (pre-roles admins) is Super Admin,
    anything unknown is Read-only."""
    if role is None or role == "":
        return SUPER_ADMIN
    return role if role in PERMS else READ_ONLY


def has(role, perm: str) -> bool:
    return perm in PERMS[effective(role)]


def permissions_of(role) -> list:
    return sorted(PERMS[effective(role)])


# ── Which areas of /api/admin each role may enter ───────────────────────────
# (methods, pattern). "*" is every method. Patterns are matched against the
# raw request path with re.fullmatch.

_ANY = "*"
_GET = ("GET", "HEAD")

# Every admin, whatever the role: who am I, and changing their own login
# address (the flow confirms through both mailboxes).
_SELF = [
    (_GET, r"/api/admin/me"),
    (("POST",), r"/api/admin/login-email/(start|verify-current|confirm)"),
    # The bell. Open to every role on purpose: the route answers only the
    # figures the caller's own role could act on, so there is nothing useful
    # for the coarse gate to refuse -- and refusing it would leave a Moderator
    # with a bell that cannot count the cases they are there to work. The POST
    # only records where this admin's own bell was last read, which is why a
    # Read-only admin may send it although it writes.
    (_GET, r"/api/admin/attention"),
    (("POST",), r"/api/admin/attention/seen"),
]

# The case and support areas. Routes inside refine with require_perm.
# Not /api/admin/stats: the dashboard's recent-users table carries addresses.
_CASEWORK = [
    (_ANY, r"/api/admin/cases(/.*)?"),
    (_ANY, r"/api/admin/support(/.*)?"),
    (_GET, r"/api/admin/report-categories"),
    (_GET, r"/api/admin/support-identities"),
    # The inbox answers only the kinds of work this role could open.
    (_GET, r"/api/admin/inbox"),
    (_GET, r"/api/admin/saved-replies"),
    (_GET, r"/api/admin/feedback/assignees"),
]

# Photo and Connect moderation: moderators only.
_MODERATION = [
    (_ANY, r"/api/admin/photo-review(/.*)?"),
    (_ANY, r"/api/admin/photo-reports(/.*)?"),
    (_ANY, r"/api/admin/safety(/.*)?"),
]

# Read-only admins may read everything except these: the images travellers
# sent as evidence, exports of people's data, and the evidence-text viewer.
_READ_ONLY_DENY = [
    r"/api/admin/support/files/.*",
    r"/api/admin/feedback/export\.csv",
    r"/api/admin/safety/evidence/.*",
]

_RULES = {
    MODERATOR: _SELF + _CASEWORK + _MODERATION,
    SUPPORT_AGENT: _SELF + _CASEWORK,
    READ_ONLY: _SELF,
}

_COMPILED = {
    role: [(methods, re.compile(pattern)) for methods, pattern in rules]
    for role, rules in _RULES.items()
}
_READ_ONLY_DENY_RE = [re.compile(p) for p in _READ_ONLY_DENY]


def allows(role, method: str, path: str) -> bool:
    """May an admin with `role` send `method` to `path` at all?"""
    role = effective(role)
    if role == SUPER_ADMIN:
        return True
    method = (method or "").upper()
    if role == READ_ONLY and method in _GET:
        if any(p.fullmatch(path) for p in _READ_ONLY_DENY_RE):
            return False
        return True
    for methods, pattern in _COMPILED[role]:
        if (methods == _ANY or method in methods) and pattern.fullmatch(path):
            return True
    return False
