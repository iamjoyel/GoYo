"""Account-ID ownership: who a legacy row belongs to, decided only on evidence.

Rows in the OWNED tables (main.ACCOUNT_EMAIL_COLUMNS) used to belong to an
address. They now belong to an account: `user_id`, with `owner_state` saying
how that was decided. This module holds the backfill that settles rows written
before the change. It never guesses. A row is assigned only on positive
evidence that the account holding the address today is the one that wrote it;
otherwise it is quarantined -- no owner, invisible to everyone -- and listed
for the owner to review (design.md, "Ownership state").

Quarantine is terminal for the backfill: it only ever looks at rows whose
state is NULL. So an address with no account today does not hand its rows to
whoever registers it tomorrow.

Pure logic with the models passed in, so main.py keeps only the wiring.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import date, datetime
from typing import Callable, Dict, Iterable, List, Optional, Sequence, Set, Tuple

OWNED = "owned"
UNOWNED = "unowned"
QUARANTINED = "quarantined"

# Why a legacy row was not assigned. Stable strings: prod-check.md queries them.
NO_ACCOUNT = "no_account"                # nobody holds the address
SEVERAL_ACCOUNTS = "several_accounts"    # it matches more than one account
PREDATES_ACCOUNT = "predates_account"    # written before the holder took it
UNPROVEN_SAME_DAY = "unproven_same_day"  # same day, address may have changed hands
UNPROVEN_UNDATED = "unproven_undated"    # no timestamp, ditto
UNKNOWN_ACQUIRED = "unknown_acquired"    # the holder's start day is unreadable
DUPLICATE_OWNER = "duplicate_owner"      # would give the owner a second one

RENAME_ACTION = "admin_login_email_changed"
_ISO_DAY = re.compile(r"^\s*(\d{4})-(\d{2})-(\d{2})")


def norm(address: Optional[str]) -> str:
    return (address or "").strip().lower()


def quarantined_copy(table: str, row_id: int) -> str:
    """What a quarantined row carries instead of an address.

    Its address moves to its ownership_reviews row. Left in place it would hold
    the legacy unique indexes on user_email -- one wallet, one profile, one
    save / visit / rating per address and place -- against the account that
    holds the address now, so the holder could not get a wallet of their own.
    It also keeps a rollback to the address-reading build from showing it to
    them. Never an address: no @."""
    return f"quarantined:{table}:{row_id}"


def parse_day(value) -> Optional[date]:
    """The calendar day of a stored timestamp, or None.

    Rows carry ISO strings (`2026-11-20T10:00:00`, `2026-11-20 10:00`);
    `users.joined` is `Nov 20, 2026`. Only the day is compared: `joined` has
    no finer precision, which is exactly why a same-day row needs more proof.
    """
    if value is None:
        return None
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    text = str(value)
    m = _ISO_DAY.match(text)
    if m:
        try:
            return date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
        except ValueError:
            return None
    try:
        return datetime.strptime(text.strip(), "%b %d, %Y").date()
    except ValueError:
        return None


@dataclass
class RenameHistory:
    """What the audit log says about addresses changing hands.

    #92's flow records `old -> new` in the detail. The one-call route before it
    (2026-07-27 to #92) recorded only the NEW address, as the actor: the
    address it freed is unknown, so all that is known is the day.
    """
    former: Set[str] = field(default_factory=set)
    # new address -> the latest day it was taken by a rename
    acquired_on: Dict[str, date] = field(default_factory=dict)
    # (new address, day) for renames whose former address was not recorded
    unrecorded: List[Tuple[str, Optional[date]]] = field(default_factory=list)


def read_rename_history(rows: Iterable[Tuple[str, Optional[str], Optional[str], object]]
                        ) -> RenameHistory:
    """`rows`: (actor, target, detail, created_at) of every rename audit row."""
    h = RenameHistory()
    for actor, target, detail, created_at in rows:
        day = parse_day(created_at)
        m = re.match(r"\s*(\S+@\S+)\s*->\s*(\S+@[^\s;]+)", detail or "")
        if m:
            old, new = norm(m.group(1)), norm(m.group(2))
            h.former.add(old)
        else:
            new = norm(target or actor)
            h.unrecorded.append((new, day))
        if day is not None and new:
            prev = h.acquired_on.get(new)
            h.acquired_on[new] = day if prev is None or day > prev else prev
    return h


@dataclass
class Holder:
    id: int
    address: str
    status: Optional[str]
    acquired_day: Optional[date]


def acquired_day(joined, address: str, history: RenameHistory) -> Optional[date]:
    """The day the account took its current address: when it was created, or
    the rename that brought it here, whichever is later."""
    days = [d for d in (parse_day(joined), history.acquired_on.get(address))
            if d is not None]
    return max(days) if days else None


def single_holder_proven(address: str, holder_acquired: Optional[date],
                         history: RenameHistory,
                         unsettled_deletions: Set[str]) -> bool:
    """True only if the address can be shown never to have had another holder.

    * no deletion record for it (other than one restored and never purged --
      the same account coming back);
    * no rename records it as a former address;
    * no rename that did not record its former address happened on or before
      the day this holder took the address. Such a rename may have freed this
      very address for them. A rename INTO this address is this holder's own
      arrival and frees a different one, so it does not count.
    The audit trail is complete for renames: the route has always written one
    row (since 2026-07-27) and audit_logs keeps 365 days. prod-check.md
    confirms the coverage before deploy.
    """
    if address in unsettled_deletions or address in history.former:
        return False
    if holder_acquired is None:
        return False
    for new, day in history.unrecorded:
        if new == address:
            continue
        if day is None or day <= holder_acquired:
            return False
    return True


def decide(address: str, row_day: Optional[date], dated: bool,
           holders: Sequence[Holder], history: RenameHistory,
           deletion_blocked: Set[str]) -> Tuple[str, Optional[Holder], Optional[str]]:
    """(state, holder, reason) for one legacy row, before the cardinality check."""
    if not address:
        return UNOWNED, None, None
    if not holders:
        return QUARANTINED, None, NO_ACCOUNT
    if len(holders) > 1:
        return QUARANTINED, None, SEVERAL_ACCOUNTS
    h = holders[0]
    if dated and row_day is not None and h.acquired_day is not None:
        if row_day > h.acquired_day:
            return OWNED, h, None
        if row_day < h.acquired_day:
            return QUARANTINED, None, PREDATES_ACCOUNT
    if h.acquired_day is None:
        return QUARANTINED, None, UNKNOWN_ACQUIRED
    if single_holder_proven(address, h.acquired_day, history, deletion_blocked):
        return OWNED, h, None
    same_day = dated and row_day is not None
    return QUARANTINED, None, (UNPROVEN_SAME_DAY if same_day else UNPROVEN_UNDATED)


@dataclass
class OwnedSpec:
    """One OWNED table for the backfill: its model, the column that dates a row
    (None when it has no creation timestamp), and the columns after user_id that
    make an owner's row unique (None when an owner may have many)."""
    model: object
    dated_by: Optional[str]
    unique_with: Optional[Tuple[str, ...]]


def _unique_key(row, spec: OwnedSpec, user_id: int):
    if spec.unique_with is None:
        return None
    return (user_id,) + tuple(getattr(row, c) for c in spec.unique_with)


def backfill(db, *, specs: Sequence[OwnedSpec], users: Iterable,
             rename_rows: Iterable, deletion_rows: Iterable,
             review_model, now: Callable[[], str]) -> Dict[str, Dict]:
    """Settle every NULL-state row of every OWNED table. Idempotent: owned,
    unowned and quarantined rows are never looked at again. Returns a report of
    counts only -- no address leaves this function except into ownership_reviews.

    `users`: User rows. `rename_rows`: (actor, target, detail, created_at).
    `deletion_rows`: (email, restored, purged_at). The caller commits.
    """
    history = read_rename_history(rename_rows)
    by_address: Dict[str, List] = {}
    for u in users:
        by_address.setdefault(norm(u.email), []).append(u)
    blocked = {norm(e) for e, restored, purged_at in deletion_rows
               if not (restored and not purged_at)}
    holders: Dict[str, List[Holder]] = {
        addr: [Holder(u.id, addr, u.status, acquired_day(u.joined, addr, history))
               for u in us]
        for addr, us in by_address.items()}

    report: Dict[str, Dict] = {}
    for spec in specs:
        model = spec.model
        table = model.__tablename__
        counts = {OWNED: 0, UNOWNED: 0, QUARANTINED: {}, "already": 0}
        # Settled rows are counted, not loaded: this runs at every worker start
        # and daily, under the schema lock, over tables that only grow. Only the
        # one-owner keys are fetched, and only for the tables that have one.
        counts["already"] = (db.query(model)
                             .filter(model.owner_state != None).count())  # noqa: E711
        taken = set()
        if spec.unique_with is not None:
            key_cols = [model.user_id] + [getattr(model, c) for c in spec.unique_with]
            taken = {tuple(k) for k in db.query(*key_cols).filter(
                model.owner_state == OWNED, model.user_id != None).all()}  # noqa: E711
        pending = (db.query(model).filter(model.owner_state == None)  # noqa: E711
                   .order_by(model.id).all())
        for row in pending:
            address = norm(row.user_email)
            day = parse_day(getattr(row, spec.dated_by)) if spec.dated_by else None
            state, holder, reason = decide(
                address, day, spec.dated_by is not None,
                holders.get(address, []), history, blocked)
            if state == OWNED:
                key = _unique_key(row, spec, holder.id)
                if key is not None and key in taken:
                    state, holder, reason = QUARANTINED, None, DUPLICATE_OWNER
                elif key is not None:
                    taken.add(key)
            if state == OWNED:
                row.user_id = holder.id
                row.owner_state = OWNED
                counts[OWNED] += 1
            elif state == UNOWNED:
                row.owner_state = UNOWNED
                counts[UNOWNED] += 1
            else:
                row.owner_state = QUARANTINED
                row.user_email = quarantined_copy(table, row.id)
                db.add(review_model(table_name=table, row_id=row.id,
                                    address=address, reason=reason,
                                    found_at=now()))
                counts[QUARANTINED][reason] = counts[QUARANTINED].get(reason, 0) + 1
        report[table] = counts
    return report


def bind_deletions(records: Iterable, users: Iterable) -> Dict[str, int]:
    """Give each legacy deletion record the account it belongs to: only when the
    address is still held by exactly one account and that account is Deleted.
    Anything else stays unbound, and an unbound record never runs a purge."""
    by_address: Dict[str, List] = {}
    for u in users:
        by_address.setdefault(norm(u.email), []).append(u)
    out = {"bound": 0, "unbound": 0}
    for rec in records:
        if rec.user_id is not None:
            continue
        holders = by_address.get(norm(rec.email), [])
        if len(holders) == 1 and holders[0].status == "Deleted":
            rec.user_id = holders[0].id
            out["bound"] += 1
        else:
            out["unbound"] += 1
    return out


def summarise(report: Dict[str, Dict]) -> str:
    """One log line of counts; never an address."""
    owned = sum(c[OWNED] for c in report.values())
    unowned = sum(c[UNOWNED] for c in report.values())
    reasons: Dict[str, int] = {}
    for c in report.values():
        for r, n in c[QUARANTINED].items():
            reasons[r] = reasons.get(r, 0) + n
    held = ", ".join(f"{r} {n}" for r, n in sorted(reasons.items())) or "none"
    return (f"[ownership] backfill: {owned} assigned, {unowned} unowned, "
            f"quarantined: {held}")
