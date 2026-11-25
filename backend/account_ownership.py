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


# Why a legacy deletion record was not bound (deleted_accounts.held_reason),
# beside NO_ACCOUNT, SEVERAL_ACCOUNTS, PREDATES_ACCOUNT, UNPROVEN_SAME_DAY and
# UNKNOWN_ACQUIRED above. Stable strings: prod-check.md queries them.
UNDATED_DELETION = "undated_deletion"        # deleted_at unreadable
HOLDER_NOT_DELETED = "holder_not_deleted"    # the holder is not a deleted account
HOLDER_HAS_RECORD = "holder_has_record"      # the holder already has an open one
SEVERAL_RECORDS = "several_records"          # more than one would bind to them
# A binding made before evidence was required, whose deletion predates the
# account's time on the address. It keeps its user_id -- nothing is unbound
# by machine -- and is held until a person has looked.
SUSPECT_BINDING = "bound_but_predates_account"
SUSPECT_SAME_DAY = "bound_but_unproven_same_day"


def _deleted_moment(value) -> Optional[datetime]:
    """deleted_at as written: a naive datetime.now() (server-local), or None
    when it cannot be read or placed on the clock (timestamp() must work)."""
    try:
        moment = datetime.fromisoformat(str(value).strip())
        moment.timestamp()
        return moment
    except (TypeError, ValueError, OverflowError, OSError):
        return None


def ownership_start(user, address: str, history: RenameHistory,
                    acquisitions: Dict[Tuple[str, int], float]
                    ) -> Tuple[Optional[date], Optional[float]]:
    """When `user` took `address`, the latest of every piece of evidence:
    (day, epoch seconds or None). The day comes from `joined` (creation) and
    the rename audit trail; the epoch from `email_since` and address_events,
    both written to the second since #99, and is given only when it is the
    latest -- a later day-precision rename makes the day the whole answer."""
    day = acquired_day(user.joined, address, history)
    stamps = [t for t in (getattr(user, "email_since", None),
                          acquisitions.get((address, user.id))) if t]
    if not stamps:
        return day, None
    try:
        epoch = float(max(stamps))
        eday = datetime.fromtimestamp(epoch).date()  # server-local, as deleted_at
    except (TypeError, ValueError, OverflowError, OSError):
        return None, None       # a stamp nobody can read proves nothing
    if day is not None and day > eday:
        return day, None
    return eday, epoch


def deletion_decision(rec, holders: Sequence, history: RenameHistory,
                      acquisitions: Dict[Tuple[str, int], float],
                      owners_with_record: Set[int]):
    """(account, None) when `rec` is proven to be the deletion of `account`;
    (None, reason) otherwise.

    Proof: the address has exactly one holder, a Deleted account with no
    open record of its own, and the record was made AFTER that account took
    the address. Since then nobody else can have held it -- the holder still
    does -- so a deletion filed under it then is theirs. A deletion from
    before (or from their first day, when only the day is known) may be an
    earlier holder's: that is the record a later sign-up must never inherit."""
    if not holders:
        return None, NO_ACCOUNT
    if len(holders) > 1:
        return None, SEVERAL_ACCOUNTS
    h = holders[0]
    if h.status != "Deleted":
        return None, HOLDER_NOT_DELETED
    if h.id in owners_with_record:
        return None, HOLDER_HAS_RECORD
    deleted = _deleted_moment(rec.deleted_at)
    if deleted is None:
        return None, UNDATED_DELETION
    day, epoch = ownership_start(h, norm(rec.email), history, acquisitions)
    if day is None:
        return None, UNKNOWN_ACQUIRED
    if epoch is not None:
        return (h, None) if deleted.timestamp() > epoch else (None, PREDATES_ACCOUNT)
    if deleted.date() > day:
        return h, None
    if deleted.date() < day:
        return None, PREDATES_ACCOUNT
    return None, UNPROVEN_SAME_DAY


def _suspect_binding(rec, account, history, acquisitions) -> Optional[str]:
    """Why a binding already made would not have been made on evidence, or
    None: its deletion is older than its account's time on the record's
    address, or -- known only to the day -- from that account's first day
    there, which deletion_decision would hold as unproven too."""
    address = norm(rec.email)
    if account is None or norm(account.email) != address:
        return None         # moved, or gone: the lifecycle holds/handles it
    deleted = _deleted_moment(rec.deleted_at)
    day, epoch = ownership_start(account, address, history, acquisitions)
    if deleted is None or day is None:
        return None
    if epoch is not None:
        return SUSPECT_BINDING if deleted.timestamp() < epoch else None
    if deleted.date() < day:
        return SUSPECT_BINDING
    if deleted.date() == day:
        return SUSPECT_SAME_DAY
    return None


def bind_deletions(records: Iterable, users: Iterable, *,
                   history: Optional[RenameHistory] = None,
                   acquisitions: Optional[Dict[Tuple[str, int], float]] = None
                   ) -> Dict:
    """Give a legacy deletion record the account it belongs to, only on
    evidence that the account held the address when the record was made
    (deletion_decision). Anything else is held: `held_reason` is set, and an
    unbound record never restores or erases anything.

    Monotone and idempotent: a record is decided once. Only records with no
    account and no reason are looked at, so a held record stays held across
    every later run -- in particular a later holder deleting their account,
    the change that used to make an old record bindable, decides nothing.
    Bindings made before this rule are checked too: one whose deletion
    predates its account's time on the address (or is from its first day,
    when only the day is known) is flagged SUSPECT_BINDING / SUSPECT_SAME_DAY
    and held, never unbound.

    `records`: every DeletedAccount row. Returns counts, plus the ids newly
    held as (id, reason) for the caller to audit; never an address."""
    history = history or RenameHistory()
    acquisitions = acquisitions or {}
    users = list(users)
    by_address: Dict[str, List] = {}
    by_id = {}
    for u in users:
        by_address.setdefault(norm(u.email), []).append(u)
        by_id[u.id] = u
    records = list(records)

    def _open(r):
        return not r.restored and not r.ledger_retired_at

    owners_with_record = {r.user_id for r in records
                          if r.user_id is not None and _open(r)}
    out = {"bound": 0, "held": {}, "suspect": 0, "newly_held": []}

    def _hold(r, reason):
        r.held_reason = reason
        out["held"][reason] = out["held"].get(reason, 0) + 1
        out["newly_held"].append((r.id, reason))

    proven: Dict[int, List] = {}
    for rec in records:
        if rec.held_reason or not _open(rec):
            continue
        if rec.user_id is None and rec.purged_at:
            continue        # erased already: nothing left for a binding to do
        if rec.user_id is not None:
            suspect = (None if rec.purged_at else _suspect_binding(
                rec, by_id.get(rec.user_id), history, acquisitions))
            if suspect:
                _hold(rec, suspect)
                out["suspect"] += 1
            continue
        account, reason = deletion_decision(
            rec, by_address.get(norm(rec.email), []), history, acquisitions,
            owners_with_record)
        if account is None:
            _hold(rec, reason)
        else:
            proven.setdefault(account.id, []).append(rec)
    for account_id, recs in proven.items():
        if len(recs) > 1:       # which one is theirs? neither is guessed
            for rec in recs:
                _hold(rec, SEVERAL_RECORDS)
            continue
        recs[0].user_id = account_id
        out["bound"] += 1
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
