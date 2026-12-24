"""Who may do what in a group, and who may be asked to join one.

A membership is one row per person per group, and its `status` says where
that person stands. The moves are:

    (no row)  -> invited, or active for the person creating the group
    invited   -> active | declined | cancelled
    active    -> left | removed
    declined, cancelled, left, removed -> invited again

Everything here fails closed: a role, action or status this module does not
know is refused, and so is a decline whose date cannot be read. "We cannot
tell when they said no" must never become "ask them again".

Pure module: standard library only (see social/__init__.py).
"""

from __future__ import annotations

import re
import unicodedata
from datetime import datetime, timedelta
from typing import Iterable, Optional

# Product choices the owner approved. MAX_PEOPLE counts open invitations too,
# so accepting one can never push a group over.
MAX_PEOPLE = 50
GROUPS_PER_DAY = 10
INVITES_PER_DAY = 50
MESSAGES_PER_MINUTE = 30
REINVITE_AFTER_DAYS = 7
MAX_DECLINES = 2
NAME_MAX = 60
# Nobody can open a closed group; what is left of it goes after this. So does a
# group that everybody has left, which until then those who kept it can read.
CLOSED_KEPT_DAYS = 30

# Stored in the database as they are written here.
ADMIN = "admin"
MEMBER = "member"

INVITED = "invited"
ACTIVE = "active"
DECLINED = "declined"
CANCELLED = "cancelled"
LEFT = "left"
REMOVED = "removed"


# --------------------------------------------------------------------------
# roles
# --------------------------------------------------------------------------

_MEMBER_ACTIONS = frozenset({
    "read", "send", "leave", "mute", "report", "edit_own",
})
_ADMIN_ACTIONS = _MEMBER_ACTIONS | {
    "delete_any", "invite", "cancel_invite", "remove", "set_role",
    "edit_group", "close",
}
_ALLOWED = {MEMBER: _MEMBER_ACTIONS, ADMIN: _ADMIN_ACTIONS}


def can(role: Optional[str], action: str) -> bool:
    """Whether an active member with this role may do this. It does not look
    at status: the caller has already established that they are in the group."""
    return action in _ALLOWED.get(role, frozenset())


# --------------------------------------------------------------------------
# status moves and invitations
# --------------------------------------------------------------------------

_MOVES = {
    None: frozenset({INVITED, ACTIVE}),
    INVITED: frozenset({ACTIVE, DECLINED, CANCELLED}),
    ACTIVE: frozenset({LEFT, REMOVED}),
    DECLINED: frozenset({INVITED}),
    CANCELLED: frozenset({INVITED}),
    LEFT: frozenset({INVITED}),
    REMOVED: frozenset({INVITED}),
}


def may_move(old_status: Optional[str], new_status: str) -> bool:
    """Whether a membership may go from one status to the other. None means
    there is no row yet; only the group's creator goes from there straight to
    active, which is the caller's to check."""
    return new_status in _MOVES.get(old_status, frozenset())


def _when(value) -> Optional[datetime]:
    """A stored time, or None when it cannot be read. Both formats in the
    database parse here ("T" or a space between date and time). They carry no
    offset, so one that does is brought to the same local clock first:
    comparing the two kinds raises."""
    if not isinstance(value, str):
        return None
    try:
        parsed = datetime.fromisoformat(value)
        if parsed.tzinfo is not None:
            parsed = parsed.astimezone().replace(tzinfo=None)
        return parsed
    except (ValueError, OverflowError, OSError):
        return None


def may_invite(status: Optional[str], declines: Optional[int],
               responded_at: Optional[str], now: str) -> Optional[str]:
    """None when this person may be invited, else why not: "already_in",
    "already_invited", "declined_twice" or "too_soon".

    `status` is None for somebody with no row. `responded_at` is when they
    answered the last invitation and only matters after a decline: a cancelled
    invitation, leaving and being removed carry no wait. The second decline is
    final for the group whatever happened in between."""
    if status == INVITED:
        return "already_invited"
    if not may_move(status, INVITED):
        # Active, or a status this version does not know.
        return "already_in"
    if (declines or 0) >= MAX_DECLINES:
        return "declined_twice"
    if status == DECLINED:
        answered, current = _when(responded_at), _when(now)
        if (answered is None or current is None
                or current - answered < timedelta(days=REINVITE_AFTER_DAYS)):
            return "too_soon"
    return None


# --------------------------------------------------------------------------
# the next admin
# --------------------------------------------------------------------------

def next_admin(members: Iterable[tuple[int, Optional[str]]]) -> Optional[int]:
    """Who takes over when the only admin goes: the longest-standing of the
    (user_id, joined_at) pairs given, or None when there is nobody. The caller
    passes only the active members who are staying.

    Equal times go to the lowest id, so the answer never depends on the order
    the rows came back in. Somebody whose joining time is missing comes last,
    but still counts: a group with people in it must have an admin."""
    def standing(member):
        user_id, joined_at = member
        joined = _when(joined_at)
        return (joined is None, joined or datetime.max, user_id)

    first = min(members, key=standing, default=None)
    return None if first is None else first[0]


# --------------------------------------------------------------------------
# names
# --------------------------------------------------------------------------

# Control characters, invisible formatting (zero-width and the marks that
# reverse the direction of text, which can make a name read as another one),
# and lone surrogates, which the database cannot store.
_UNSEEN = frozenset({"Cc", "Cf", "Cs"})

# The two invisible characters that carry meaning: Malayalam and Persian
# spellings need them inside words, and a family emoji is people joined by
# them. They are kept only where there is something on both sides to join.
_JOINERS = frozenset("\u200c\u200d")

# The flags of England, Scotland and Wales: a black flag, then its region in
# invisible letters. Only these spellings, because the same letters could hide
# text anywhere else.
_FLAGS = re.compile(
    "(\U0001f3f4\U000e0067\U000e0062(?:\U000e0065\U000e006e\U000e0067"
    "|\U000e0073\U000e0063\U000e0074|\U000e0077\U000e006c\U000e0073)"
    "\U000e007f)")

# Letters and symbols that draw nothing (Hangul fillers, the empty Braille
# cell). Allowed in a name, but they cannot be all of it.
_BLANK = frozenset("\u3164\u115f\u1160\uffa0\u2800")


def _joins(text: str, i: int) -> bool:
    """Whether the joiner at i has a character to join on each side: not the
    end of the text, not a space, not another joiner.

    After a virama (combining class 9) the right side may be the end of the
    word: older Malayalam spells its final consonants that way."""
    before, after = text[i - 1:i], text[i + 1:i + 2]
    if not before or before.isspace() or before in _JOINERS:
        return False
    if not after or after.isspace():
        return unicodedata.combining(before) == 9
    return after not in _JOINERS


def _visible(ch: str) -> bool:
    """Whether this character shows anything by itself. A mark (Mn: accents,
    emoji variation selectors) needs a character to sit on."""
    return not (ch.isspace() or ch in _JOINERS or ch in _BLANK
                or unicodedata.category(ch) == "Mn")


# Not defined yet, but Unicode keeps them for characters that draw nothing. Any
# other undefined one may be an emoji newer than this Python, which does show.
_SET_ASIDE = re.compile("[\u2065\ufff0-\ufff8\U000e0000-\U000e0fff]")


def as_read(name: str) -> str:
    """The name without the parts that draw nothing by themselves, for checking
    its words: a joiner kept for a spelling can also split a rude word in two.
    Never stored or shown, since a real spelling may need them."""
    # Some control characters count as spaces, but only these break a line or
    # a word where it is shown.
    return "".join(ch for ch in name if ch in "\t\n\r\x0b\x0c" or (
        unicodedata.category(ch) not in _UNSEEN and not _SET_ASIDE.match(ch)
        and (ch.isspace() or _visible(ch))))


def clean_name(raw, most: int = NAME_MAX) -> Optional[str]:
    """A name fit to show and store, a group's unless `most` says how long
    another may be, or None when there is not one: not text, nothing visible
    after cleaning, or longer than `most`. Too long is refused rather than cut,
    so nobody's group gets a name they did not type.

    Line breaks and tabs are control characters too, but they become a space
    instead of vanishing, or "Skye<newline>May" would turn into "SkyeMay"."""
    if not isinstance(raw, str):
        return None
    # split() with a group puts every flag at an odd place in the list.
    seen = "".join(part if n % 2 else "".join(
                       ch for ch in part
                       if ch.isspace() or ch in _JOINERS
                       or unicodedata.category(ch) not in _UNSEEN)
                   for n, part in enumerate(_FLAGS.split(raw)))
    # After the line above, so a joiner is judged by the neighbours it will
    # really have.
    seen = "".join(ch for i, ch in enumerate(seen)
                   if ch not in _JOINERS or _joins(seen, i))
    name = " ".join(seen.split())
    if len(name) > most or not any(map(_visible, name)):
        return None
    return name
