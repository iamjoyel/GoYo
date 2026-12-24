"""Group rules: who may do what, how a membership moves, who can be invited,
who takes over as admin, and what a group may be called.

The role table and the status moves are written out here in full, not read
back from the module, so a rule cannot change without a test saying so.
"""

import ast
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

from social import groups
from social.groups import (
    ACTIVE,
    ADMIN,
    CANCELLED,
    DECLINED,
    INVITED,
    LEFT,
    MEMBER,
    REMOVED,
    can,
    clean_name,
    may_invite,
    may_move,
    next_admin,
)

EVERYONE = ["read", "send", "leave", "mute", "report", "edit_own"]
ADMINS_ONLY = ["delete_any", "invite", "cancel_invite", "remove", "set_role",
               "edit_group", "close"]
STATUSES = ["invited", "active", "declined", "cancelled", "left", "removed"]

NOW = datetime(2026, 12, 23, 12, 0, 0)


def _ago(**kw):
    return (NOW - timedelta(**kw)).isoformat()


def test_the_limits_are_the_approved_ones():
    assert groups.MAX_PEOPLE == 50
    assert groups.GROUPS_PER_DAY == 10
    assert groups.INVITES_PER_DAY == 50
    assert groups.MESSAGES_PER_MINUTE == 30
    assert groups.REINVITE_AFTER_DAYS == 7
    assert groups.MAX_DECLINES == 2
    assert groups.NAME_MAX == 60


def test_the_stored_words():
    """These go into the database, so they cannot change later."""
    assert [ADMIN, MEMBER] == ["admin", "member"]
    assert [INVITED, ACTIVE, DECLINED, CANCELLED, LEFT, REMOVED] == STATUSES


# --------------------------------------------------------------------------
# roles
# --------------------------------------------------------------------------

@pytest.mark.parametrize("action", EVERYONE)
def test_members_and_admins_both_may(action):
    assert can("member", action) is True
    assert can("admin", action) is True


@pytest.mark.parametrize("action", ADMINS_ONLY)
def test_only_admins_may(action):
    assert can("member", action) is False
    assert can("admin", action) is True


@pytest.mark.parametrize("role", [None, "", "owner", "Admin"])
def test_an_unknown_role_may_do_nothing(role):
    assert not any(can(role, a) for a in EVERYONE + ADMINS_ONLY)


@pytest.mark.parametrize("action", [None, "", "erase", "Read"])
def test_an_unknown_action_is_refused_even_to_an_admin(action):
    assert can("admin", action) is False
    assert can("member", action) is False


# --------------------------------------------------------------------------
# status moves
# --------------------------------------------------------------------------

LEGAL_MOVES = {
    (None, "invited"),
    (None, "active"),  # the creator
    ("invited", "active"),
    ("invited", "declined"),
    ("invited", "cancelled"),
    ("active", "left"),
    ("active", "removed"),
    ("declined", "invited"),
    ("cancelled", "invited"),
    ("left", "invited"),
    ("removed", "invited"),
}


@pytest.mark.parametrize("old", [None] + STATUSES)
@pytest.mark.parametrize("new", [None] + STATUSES)
def test_every_status_move(old, new):
    assert may_move(old, new) is ((old, new) in LEGAL_MOVES)


def test_an_unknown_status_moves_nowhere():
    assert not any(may_move("banned", new) for new in STATUSES)
    assert not any(may_move(old, "banned") for old in [None] + STATUSES)


# --------------------------------------------------------------------------
# invitations
# --------------------------------------------------------------------------

def test_a_first_invitation_is_allowed():
    assert may_invite(None, 0, None, NOW.isoformat()) is None


def test_somebody_in_or_already_asked_is_not_invited_again():
    assert may_invite("active", 0, None, NOW.isoformat()) == "already_in"
    assert may_invite("invited", 0, None, NOW.isoformat()) == "already_invited"


@pytest.mark.parametrize("status", ["cancelled", "left", "removed"])
def test_the_wait_is_only_for_a_decline(status):
    assert may_invite(status, 0, _ago(minutes=1), NOW.isoformat()) is None
    # One old decline does not bring the wait back.
    assert may_invite(status, 1, _ago(minutes=1), NOW.isoformat()) is None


def test_a_decline_waits_seven_days():
    now = NOW.isoformat()
    assert may_invite("declined", 1, _ago(minutes=1), now) == "too_soon"
    assert may_invite("declined", 1, _ago(days=7, seconds=-1), now) == "too_soon"
    assert may_invite("declined", 1, _ago(days=7), now) is None


def test_both_stored_time_formats_are_read():
    now = "2026-12-23 12:00:00"
    assert may_invite("declined", 1, "2026-12-16 12:00:01", now) == "too_soon"
    assert may_invite("declined", 1, "2026-12-16 12:00:00", now) is None
    assert may_invite("declined", 1, "2026-12-16T11:59:59.123456", now) is None


@pytest.mark.parametrize("bad", [None, "", "soon", 0, "2026-13-45 00:00:00"])
def test_a_decline_with_an_unreadable_time_refuses(bad):
    assert may_invite("declined", 1, bad, NOW.isoformat()) == "too_soon"
    assert may_invite("declined", 1, _ago(days=30), bad) == "too_soon"


def test_a_decline_dated_in_the_future_refuses():
    assert may_invite("declined", 1, _ago(days=-30), NOW.isoformat()) == "too_soon"


def test_a_time_with_an_offset_is_compared_not_crashed_on():
    aware = (NOW - timedelta(days=30)).isoformat() + "+00:00"
    assert may_invite("declined", 1, aware, NOW.isoformat()) is None


@pytest.mark.parametrize("status", ["declined", "cancelled", "left", "removed"])
@pytest.mark.parametrize("declines", [2, 3])
def test_a_second_decline_is_final(status, declines):
    assert may_invite(status, declines, _ago(days=365),
                      NOW.isoformat()) == "declined_twice"


def test_a_decline_with_no_count_still_waits():
    assert may_invite("declined", None, _ago(days=1),
                      NOW.isoformat()) == "too_soon"


def test_an_unknown_status_is_refused():
    assert may_invite("banned", 0, None, NOW.isoformat()) == "already_in"


@pytest.mark.parametrize("status", [None] + STATUSES)
def test_an_allowed_invitation_is_always_a_legal_move(status):
    if may_invite(status, 0, _ago(days=30), NOW.isoformat()) is None:
        assert may_move(status, "invited")


# --------------------------------------------------------------------------
# the next admin
# --------------------------------------------------------------------------

def test_the_longest_standing_member_is_next():
    assert next_admin([(3, _ago(days=1)), (9, _ago(days=5)),
                       (1, _ago(days=2))]) == 9


def test_a_tie_goes_to_the_lowest_id():
    same = _ago(days=1)
    assert next_admin([(12, same), (4, same), (7, same)]) == 4


def test_a_missing_or_unreadable_time_sorts_last():
    assert next_admin([(1, None), (2, "soon"), (3, _ago(days=1))]) == 3
    assert next_admin([(5, None), (2, None)]) == 2


def test_the_two_time_formats_are_ordered_by_time_not_by_text():
    # As text the space sorts before the T, which would pick 1.
    assert next_admin([(1, "2026-12-01 18:00:00"),
                       (2, "2026-12-01T09:00:00")]) == 2


def test_nobody_left_means_no_admin():
    assert next_admin([]) is None
    assert next_admin(iter(())) is None


# --------------------------------------------------------------------------
# names
# --------------------------------------------------------------------------

@pytest.mark.parametrize("raw, cleaned", [
    ("Skye in May", "Skye in May"),
    ("  Skye   in\tMay \n", "Skye in May"),
    ("Skye\r\nMay", "Skye May"),
    ("Sk\x00ye\x07", "Skye"),
    ("Sk\u200bye\u2060\ufeff", "Skye"),
    ("\u202eSkye\u202c \u2066May\u2069", "Skye May"),
    ("Skye \u200b May", "Skye May"),
    ("Sk\ud800ye", "Skye"),
    ("\u0b87\u0bb2\u0b99\u0bcd\u0b95\u0bc8 \U0001f3d4\ufe0f",
     "\u0b87\u0bb2\u0b99\u0bcd\u0b95\u0bc8 \U0001f3d4\ufe0f"),
])
def test_names_are_cleaned(raw, cleaned):
    assert clean_name(raw) == cleaned


@pytest.mark.parametrize("raw", [
    None, 7, b"Skye", ["Skye"], "", "   ", "\u200b\u202e\x00", "\n\t",
])
def test_no_usable_name_is_none(raw):
    assert clean_name(raw) is None


@pytest.mark.parametrize("name", [
    "\U0001f468\u200d\U0001f469\u200d\U0001f467 trip",  # one family emoji
    "\u2764\ufe0f\u200d\U0001f525",  # heart on fire: a selector, then a joiner
    "\u0d28\u0d28\u0d4d\u200d\u0d2e",  # Malayalam, a joiner after the virama
    "\u0d05\u0d35\u0d28\u0d4d\u200d",  # the older spelling, which ends a word with one
    "\u0d05\u0d35\u0d28\u0d4d\u200d trip",
    "\u0645\u06cc\u200c\u062e\u0648\u0627\u0647\u0645",  # Persian, "I want"
])
def test_a_joiner_inside_a_word_or_emoji_is_kept(name):
    assert clean_name(name) == name


@pytest.mark.parametrize("j", ["\u200c", "\u200d"])
@pytest.mark.parametrize("raw, cleaned", [
    ("{j}Skye{j}", "Skye"),
    ("Sk{j}{j}ye", "Skye"),
    ("Skye{j} {j}May", "Skye May"),
    ("Skye {j} May", "Skye May"),
    # Judged by what is left beside it once the other characters are gone.
    ("Skye{j}\u200b", "Skye"),
    ("Sk{j}\u200b{j}ye", "Skye"),
    ("Sk\u202e{j}ye", "Sk{j}ye"),
])
def test_a_joiner_with_nothing_to_join_is_dropped(j, raw, cleaned):
    once = clean_name(raw.replace("{j}", j))
    assert once == cleaned.replace("{j}", j)
    assert clean_name(once) == once


@pytest.mark.parametrize("raw", [
    "\u200d", "\u200c\u200d", "\u200d \u200c",
    "\u3164", "\u3164 \u3164", "\u115f\u1160", "\uffa0", "\u2800\u2800",
    "\u3164\u200d\u3164",
    "\ufe0f",
])
def test_a_name_nobody_could_see_is_none(raw):
    assert clean_name(raw) is None


def test_blank_letters_beside_visible_ones_are_left_alone():
    assert clean_name("Skye\u3164May") == "Skye\u3164May"


def test_the_length_is_measured_after_cleaning():
    assert clean_name("x" * 60) == "x" * 60
    assert clean_name("x" * 61) is None
    assert clean_name("  " + "x" * 60 + "\u200b" * 5) == "x" * 60


# --------------------------------------------------------------------------
# doctrine
# --------------------------------------------------------------------------

def test_the_package_imports_only_the_standard_library():
    for path in Path(groups.__file__).parent.glob("*.py"):
        if path.name.startswith("test_"):
            continue
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
            if isinstance(node, ast.Import):
                names = [a.name for a in node.names]
            elif isinstance(node, ast.ImportFrom) and node.level == 0:
                names = [node.module]
            else:
                continue
            for name in names:
                assert name.split(".")[0] in sys.stdlib_module_names, path.name


# The flags of Scotland, England and Wales are a black flag followed by
# invisible letters. Those letters are invisible everywhere else too, so only
# these three spellings may keep them.
_SCOTLAND = "\U0001f3f4\U000e0067\U000e0062\U000e0073\U000e0063\U000e0074\U000e007f"
_ENGLAND = "\U0001f3f4\U000e0067\U000e0062\U000e0065\U000e006e\U000e0067\U000e007f"
_WALES = "\U0001f3f4\U000e0067\U000e0062\U000e0077\U000e006c\U000e0073\U000e007f"


@pytest.mark.parametrize("flag", [_SCOTLAND, _ENGLAND, _WALES])
def test_a_home_nation_flag_is_kept(flag):
    assert groups.clean_name(f"{flag} Skye") == f"{flag} Skye"
    assert groups.clean_name(flag) == flag


def test_invisible_letters_anywhere_else_are_dropped():
    hidden = "\U000e0068\U000e0069"
    assert groups.clean_name(f"Skye{hidden}") == "Skye"
    assert groups.clean_name(f"{_SCOTLAND}{hidden}") == _SCOTLAND
    assert groups.clean_name(f"\U0001f3f4{hidden}\U000e007f") == "\U0001f3f4"


def test_an_offset_is_converted_not_dropped():
    """An hour short of the week, written in UTC-12: with the offset dropped
    it reads as at least half a day older, and the wait would be over."""
    now = datetime(2026, 12, 23, 12, 0, 0)
    answered = (now - timedelta(days=6, hours=23)).astimezone(
        timezone(timedelta(hours=-12)))
    assert now - answered.replace(tzinfo=None) > timedelta(days=7)
    assert groups.may_invite("declined", 1, answered.isoformat(),
                             now.isoformat()) == "too_soon"


def test_the_letters_read_past_what_draws_nothing():
    for hidden in ("\u200c", "\u200d", "\ufe0f", "\u034f", "\u3164", "\u2800"):
        assert groups.as_read(f"Sk{hidden}ye trip") == "Skye trip"
    # Control characters that count as spaces, and code points nobody has
    # defined yet but which are set aside for things that draw nothing.
    for hidden in ("\x1c", "\x1f", "\x85", "\u2065", "\ufff0", "\U000e0002"):
        assert groups.as_read(f"Sk{hidden}ye") == "Skye"
    assert groups.as_read("Skye & May 2027") == "Skye & May 2027"
    assert groups.as_read("Skye\n\tMay") == "Skye\n\tMay"
    # A line break of another kind, and an emoji newer than this Python: taken
    # out, either would run two innocent words together.
    for shown in ("\x0b", "\x0c", "\U0001fae9"):
        assert groups.as_read(f"rap{shown}every") == f"rap{shown}every"


def test_a_time_outside_the_calendar_is_unreadable_not_a_crash():
    assert groups.may_invite("declined", 1, "0001-01-01T00:00:00+14:00",
                             "2026-12-23T12:00:00") == "too_soon"
