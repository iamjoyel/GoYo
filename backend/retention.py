"""What the database is allowed to keep, and for how long.

Auto-deleting old rows is the cheapest way to keep Supabase usage flat. Two
tables here had no cleanup at all and grew forever: `login_events` gains a row
every time the app is opened on a device, and `login_codes` gains one per OTP
request and is garbage the moment `expires_at` passes.

The rule every policy follows:

    Aggregates and user-owned data persist. Everything transient expires.

So saved trips, saved places, ratings, visits and photos are never touched --
they were given to us, and clearing them up to save disk would be taking
something rather than tidying. What goes is the exhaust: dead one-time codes,
old diagnostics, log rows nobody will read, and the bulky JSON of plans nobody
saved (whose LEARNING value has already been folded into the preference
profile, which is permanent and tiny).

Adding a policy is one entry in POLICIES -- the same "extend by adding a row,
not by changing the architecture" rule the behaviour-event stream follows.

Swept by the maintenance scheduler already in main.py
(`run_scheduled_maintenance`), which holds a database-backed claim so only one
uvicorn worker sweeps per interval.
"""

from __future__ import annotations

from dataclasses import dataclass
import time
from datetime import datetime, timedelta
from typing import Callable

from sqlalchemy import and_, exists, func, or_, select

# --------------------------------------------------------------------------
# Retention windows. Each is a judgement about how long the data is still
# worth something, not a storage calculation -- see `why` on each policy.
# --------------------------------------------------------------------------

LOGIN_CODE_GRACE_HOURS = 24
LOGIN_EVENT_RETENTION_DAYS = 90
TELEMETRY_RETENTION_DAYS = 30
AUDIT_LOG_RETENTION_DAYS = 365
UNSAVED_PLAN_RETENTION_DAYS = 14
BEHAVIOUR_EVENT_RETENTION_DAYS = 180
FEEDBACK_RETENTION_DAYS = 365
PUSH_DEVICE_RETENTION_DAYS = 60
# Secure Nearby & safety (main.py). Evidence is the one place the server holds
# words from an offline conversation, so it has the tightest rule: it goes
# when its case allows (purge_after, set when the case closes), not on a
# calendar of its own.
NEARBY_KEY_CHALLENGE_HOURS = 24
SAFETY_EVIDENCE_GRACE_HOURS = 1
RISK_SIGNAL_RETENTION_DAYS = 180
REVOKED_NEARBY_KEY_RETENTION_DAYS = 365
LINK_CONSENT_RETENTION_DAYS = 30
CLOSED_REPORT_RETENTION_DAYS = 730
# Addresses changing hands (main.AddressEvent). The longest any check reads
# one: a sign-up ticket, 30 minutes (SIGNUP_TICKET_TTL_MIN); the reuse fence,
# 2 minutes (ADDRESS_REUSE_FENCE_S); a cached session check, 30 seconds
# (_TV_TTL_S); a write's own request. test_address_event_retention pins this
# above all of them, and below the 90 days sign-in history is kept.
ADDRESS_EVENT_RETENTION_DAYS = 30
# Groups made and invitations sent (main.ConnectGroupAction). The daily limits
# read one day back; the rest is for a phone that retries late.
GROUP_ACTION_RETENTION_DAYS = 30

# Rows examined per table per sweep. The sweep runs daily and its whole point
# is to bound tables that grow without limit, so it must not be the thing that
# loads one of them whole -- login_events gains a row on every app open, and
# after a year of real use that is the single most likely way to exhaust a
# small VM's memory. Anything left over is caught by the next sweep; falling
# behind is recoverable, running out of memory is not.
SWEEP_BATCH_SIZE = 5000
# Batches per table per sweep. A batch is read past rows that cannot go yet --
# an unreadable stamp, or one the parse puts after the cutoff -- by a cursor,
# so they cannot stand in front of the expired rows behind them; this bounds
# how far one sweep reads (SWEEP_BATCH_SIZE x this), and the next sweep goes
# on from the start, minus the unreadable rows it has recorded.
SWEEP_MAX_BATCHES = 4


@dataclass(frozen=True)
class RetentionPolicy:
    """One rule: this table, this age, for this reason.

    `why` is not decoration. A retention sweep deletes real data permanently,
    and anyone reading this list should be able to see what goes and on what
    grounds without opening the implementation.
    """

    name: str
    table: str
    max_age_hours: float
    why: str
    # Attribute on the model holding an ISO timestamp; rows older than
    # max_age_hours by this field are removed.
    age_field: str = "created_at"
    # Optional: given the model, returns a SQL condition a row must meet to
    # be eligible. Age alone is not always the whole rule -- a generated plan
    # the traveller kept must survive however old it is. It is SQL, not a
    # Python check, so it filters the batch rather than being applied inside
    # it, and so the delete can ask it again.
    eligible: "Callable[[object], object] | None" = None
    # Optional: called with (db, ids) before those rows go, so a policy can
    # take dependent rows with it rather than stranding them.
    cascade: "Callable[[object, list[int]], None] | None" = None
    # The age field holds epoch seconds (a float, time.time()) rather than an
    # ISO string. Such a stamp is exact in SQL, so it is compared there alone.
    age_epoch: bool = False


POLICIES: list[RetentionPolicy] = [
    RetentionPolicy(
        name="login_codes",
        table="login_codes",
        age_field="expires_at",
        max_age_hours=LOGIN_CODE_GRACE_HOURS,
        why=("A one-time code is dead the moment it expires. The day's grace "
             "exists only so 'I never got my code' is still answerable, which "
             "is asked hours later, never days."),
    ),
    RetentionPolicy(
        name="admin_email_changes",
        table="admin_email_changes",
        age_field="expires_at",
        max_age_hours=LOGIN_CODE_GRACE_HOURS,
        why=("An admin's login-email change that was never finished. It holds "
             "two addresses and a code that died when it expired; a change "
             "that completes deletes its own row, so only abandoned ones are "
             "left for this. Same grace as a login code."),
    ),
    RetentionPolicy(
        name="login_events",
        table="login_events",
        max_age_hours=LOGIN_EVENT_RETENTION_DAYS * 24,
        why=("Device history: a row per app open, so this is the fastest "
             "growing table in the database. Kept longer than ordinary logs "
             "on purpose -- 'where has my account been signed in' is a "
             "security question, and a month is a short memory for it."),
    ),
    RetentionPolicy(
        name="telemetry_events",
        table="telemetry_events",
        max_age_hours=TELEMETRY_RETENTION_DAYS * 24,
        why=("Crash and performance samples. Useful while a release is live "
             "and worthless once it is superseded; nobody debugs against a "
             "month-old build."),
    ),
    RetentionPolicy(
        name="behaviour_events",
        table="behaviour_events",
        max_age_hours=BEHAVIOUR_EVENT_RETENTION_DAYS * 24,
        why=("The raw learning signal. Each event is folded into the "
             "traveller's preference profile as it arrives, and THAT is "
             "permanent -- so expiring the stream loses no learning, only "
             "the ability to replay it. Six months is long enough to rebuild "
             "a profile from scratch if the aggregation ever needs changing."),
    ),
    RetentionPolicy(
        name="generated_itineraries",
        table="generated_itineraries",
        max_age_hours=UNSAVED_PLAN_RETENTION_DAYS * 24,
        eligible=lambda m: m.saved_itinerary_id.is_(None),
        cascade=lambda db, ids: _delete_itinerary_items(db, ids),
        why=("Plans nobody saved. What they taught has already been folded "
             "into the traveller's preference profile, which is permanent -- "
             "so this loses no learning, only the ability to replay it. A "
             "plan the traveller DID save is never swept, however old."),
    ),
    RetentionPolicy(
        name="audit_logs",
        table="audit_logs",
        max_age_hours=AUDIT_LOG_RETENTION_DAYS * 24,
        why=("The admin/security trail. A year is the shortest window that "
             "still answers 'who changed this, and when' after the fact."),
    ),
    RetentionPolicy(
        name="app_feedback",
        table="app_feedback",
        max_age_hours=FEEDBACK_RETENTION_DAYS * 24,
        why=("Tester feedback, kept as triage records -- what was reported "
             "and which build fixed it. A year covers any release history "
             "anyone will ask about; older than that, the build it names is "
             "long gone."),
    ),
    RetentionPolicy(
        name="push_devices",
        table="push_devices",
        age_field="last_seen_at",
        max_age_hours=PUSH_DEVICE_RETENTION_DAYS * 24,
        why=("A phone's push address. The app refreshes last_seen_at at "
             "most once a day while it is in use (since 1.0.0+41; at once "
             "when the token, session or account changes), so only an "
             "install that has not been opened in two months ages out -- "
             "and an uninstalled app never says "
             "goodbye, so age is the only way its row ever goes. FCM's own "
             "guidance treats a token unused for about a month as stale; two "
             "spares the traveller who simply had a quiet month."),
    ),
    RetentionPolicy(
        name="nearby_key_challenges",
        table="nearby_key_challenges",
        max_age_hours=NEARBY_KEY_CHALLENGE_HOURS,
        why=("Single-use registration nonces, dead ten minutes after they "
             "are issued. A day keeps them long enough to read a failed "
             "registration back from the logs."),
    ),
    RetentionPolicy(
        name="safety_evidence",
        table="safety_evidence",
        age_field="purge_after",
        max_age_hours=SAFETY_EVIDENCE_GRACE_HOURS,
        why=("Reported Nearby messages, wrapped at rest. They exist to decide "
             "a case and any appeal of it, so they go when the case says so: "
             "90 days after it closes, or once a linked action and its 30-day "
             "appeal window are over -- never more than a year. An open case "
             "has no purge_after and is never swept."),
    ),
    RetentionPolicy(
        name="risk_signals",
        table="risk_signals",
        max_age_hours=RISK_SIGNAL_RETENTION_DAYS * 24,
        why=("Counts of what local safety rules noticed. Half a year is "
             "enough to see a pattern; older than that, a count describes "
             "behaviour nobody can act on any more."),
    ),
    RetentionPolicy(
        name="nearby_device_keys",
        table="nearby_device_keys",
        age_field="revoked_at",
        max_age_hours=REVOKED_NEARBY_KEY_RETENTION_DAYS * 24,
        why=("A retired phone's Nearby keys. Reports filed offline arrive "
             "late and name a key, so a retired key stays a year to still "
             "reach its account; active keys are never swept."),
        eligible=lambda m: m.revoked_at.isnot(None),
    ),
    RetentionPolicy(
        name="nearby_link_consents",
        table="nearby_link_consents",
        age_field="expires_at",
        max_age_hours=LINK_CONSENT_RETENTION_DAYS * 24,
        why=("Offline 'Add on Connect' statements. Each expires within 72 "
             "hours; a month past that it has done its work (the match "
             "exists, or never will)."),
    ),
    RetentionPolicy(
        name="safety_reports",
        table="safety_reports",
        age_field="resolved_at",
        max_age_hours=CLOSED_REPORT_RETENTION_DAYS * 24,
        why=("Closed reports, kept two years so repeat behaviour stays "
             "visible to the next moderator. Open cases are never swept, and "
             "a report's evidence goes with it."),
        eligible=lambda m: m.status.in_(("Actioned", "Dismissed")),
        cascade=lambda db, ids: _delete_report_evidence(db, ids),
    ),
    RetentionPolicy(
        name="photo_reports",
        table="photo_reports",
        age_field="closed_at",
        max_age_hours=CLOSED_REPORT_RETENTION_DAYS * 24,
        why=("Travellers' reports about spot photos, kept as long as closed "
             "safety reports: a copyright complaint has to be readable after "
             "the photo is gone. One still open is never swept. Since cases, "
             "solving one closes it, and its conversations, files, notes and "
             "timeline go with it."),
        eligible=lambda m: m.closed_at.isnot(None),
        cascade=lambda db, ids: _delete_photo_report_children(db, ids),
    ),
    RetentionPolicy(
        name="address_events",
        table="address_events",
        age_field="at",
        age_epoch=True,
        max_age_hours=ADDRESS_EVENT_RETENTION_DAYS * 24,
        why=("Each row is an email address that was taken or released, with "
             "the account that did it. They exist for checks that last "
             "minutes -- the reuse fence, an outstanding sign-up ticket, a "
             "write already in flight -- so a month is a wide margin and no "
             "more. The longer-lived record of an admin's address change is "
             "its audit_logs entry, kept a year under its own policy; who "
             "holds an address now, and since when, is users.email and "
             "users.email_since. Rows from before this policy go the same "
             "way: by age."),
    ),
    RetentionPolicy(
        name="connect_group_actions",
        table="connect_group_actions",
        age_field="created_at",
        max_age_hours=GROUP_ACTION_RETENTION_DAYS * 24,
        why=("One row for each group made and each invitation sent, kept to "
             "count the daily limits, which look one day back. Older ones say "
             "only that an account made a group once, which nobody needs to "
             "know after the group is gone."),
    ),
]


def run_retention(db) -> dict[str, int]:
    """Apply every policy. Returns rows removed, per policy name.

    Deliberately per-policy and defensive: one table whose model is missing or
    whose rows are malformed must not stop the others from being swept, and
    housekeeping must never be the thing that takes the API down.
    """
    # Imported here rather than at module scope: main.py imports this module,
    # so a top-level import of main would be circular.
    import main

    report: dict[str, int] = {}
    for policy in POLICIES:
        model = _model_for(main, policy.table)
        if model is None:
            # A policy for a table this deployment does not have yet is a
            # no-op, not a crash -- policies land with the migrations that
            # create their tables, and the two can arrive out of order.
            report[policy.name] = 0
            continue
        try:
            expire = _expire_epoch if policy.age_epoch else _expire
            report[policy.name] = expire(db, model, policy)
        except Exception as exc:  # noqa: BLE001 -- housekeeping never fatal
            db.rollback()
            print(f"[retention] {policy.name} failed: {exc}")
            report[policy.name] = 0
    return report


def _model_for(main_module, table: str):
    for value in vars(main_module).values():
        if getattr(value, "__tablename__", None) == table:
            return value
    return None


def _age_key(column):
    """The age as text whose order is time order.

    Stamps are strings in two shapes: ISO "YYYY-MM-DDTHH:MM:SS[.ffffff]" and
    the older "YYYY-MM-DD HH:MM:SS" (_now_str). They differ only in the
    separator, so with the T made a space, comparing the text compares the
    times -- the same in SQLite and Postgres, with no backfill and no new
    column. Left as they are, a space sorts before "T", so on any one day
    every legacy row would sort first whatever its time.
    """
    return func.replace(column, "T", " ")


def _due(model, policy: RetentionPolicy, cutoff: datetime) -> list:
    """SQL conditions a row must meet to go: dated, past the cutoff, and
    eligible by the policy's own rule.

    They filter the batch rather than being checked inside it, so the batch
    is spent only on rows that can actually go. Checked afterwards, a batch's
    worth of rows that must stay -- older saved plans, open cases, blank
    stamps -- would fill every batch, and the expired rows behind them would
    never be reached.
    """
    column = getattr(model, policy.age_field)
    due = [
        # Shaped like a date. NULL fails this (open cases, active keys), and
        # so does "" -- which is not NULL, and sorts before every date.
        column.like("____-__-__%"),
        # A plain range on the raw column, so an index can narrow the scan.
        # Every row past the cutoff is dated no later than the cutoff's day,
        # so this keeps all of them; the next line does the exact cut.
        column < (cutoff + timedelta(days=1)).date().isoformat(),
        _age_key(column) < cutoff.isoformat(sep=" "),
    ]
    if policy.eligible is not None:
        due.append(policy.eligible(model))
    return due


def _expire(db, model, policy: RetentionPolicy) -> int:
    """Every batch of this policy's due rows, oldest first, up to
    SWEEP_MAX_BATCHES. Returns rows removed."""
    import main

    cutoff = datetime.now() - timedelta(hours=policy.max_age_hours)
    column = getattr(model, policy.age_field)
    review = main.RetentionReviewRow
    _forget_corrected(db, model, policy, review)
    due = _due(model, policy, cutoff)
    # Unreadable stamps already recorded (as they still are) are not read
    # again: see RetentionReviewRow. Only the choice skips them; the delete's
    # re-check below has no need to.
    unrecorded = ~exists().where(and_(review.table_name == policy.table,
                                      review.row_id == model.id,
                                      review.raw_value == column))
    removed, after = 0, None
    for _ in range(SWEEP_MAX_BATCHES):
        q = db.query(model.id, column).filter(*due, unrecorded)
        if after is not None:
            # A cursor, not an offset: the rows this batch deletes are gone
            # from the next one's count, and the ones it had to keep are
            # passed rather than met again.
            key, last_id = after
            q = q.filter(or_(_age_key(column) > key,
                             and_(_age_key(column) == key, model.id > last_id)))
        # Bounded per batch -- see SWEEP_BATCH_SIZE. Oldest first, then by id
        # so the order is total, and only among rows that may go (see _due).
        rows = (q.order_by(_age_key(column).asc(), model.id.asc())
                 .limit(SWEEP_BATCH_SIZE).all())
        if not rows:
            break
        last_id, last_raw = rows[-1]
        after = (last_raw.replace("T", " "), last_id)
        ids, unreadable = [], []
        for row_id, raw in rows:
            stamp = _parse(raw)
            if stamp is not None and stamp.tzinfo is not None:
                # Every writer stores naive local time, like the cutoff; an
                # offset stamp compared as-is would raise and stop the policy.
                stamp = stamp.astimezone().replace(tzinfo=None)
            if stamp is None:
                # The SQL said "old"; Python must agree. An age we cannot
                # establish is not an age we may act on -- better a stray row
                # forever than deleting one on a guess. Recorded for review.
                unreadable.append((row_id, raw))
                continue
            if stamp >= cutoff:
                continue    # readable, and not due yet: passed by the cursor
            ids.append(row_id)
        if unreadable:
            _record_unreadable(db, review, policy, unreadable)
        removed += _delete_due(db, model, policy, due, ids)
        if len(rows) < SWEEP_BATCH_SIZE:
            break
    return removed


def _record_unreadable(db, review, policy: RetentionPolicy, rows) -> None:
    """Note rows whose stamp cannot be read, for a person to look at. One
    entry per row; a later unreadable stamp on the same row replaces it."""
    found = {r.row_id: r for r in db.query(review).filter(
        review.table_name == policy.table,
        review.row_id.in_([row_id for row_id, _raw in rows]))}
    now = datetime.now().isoformat()
    for row_id, raw in rows:
        entry = found.get(row_id)
        if entry is None:
            db.add(review(table_name=policy.table, row_id=row_id,
                          raw_value=raw, found_at=now))
        elif entry.raw_value != raw:
            entry.raw_value, entry.found_at = raw, now
    db.commit()
    print(f"[retention] {policy.name}: {len(rows)} row(s) with an unreadable "
          f"{policy.age_field} recorded for review in retention_review_rows")


def _forget_corrected(db, model, policy: RetentionPolicy, review) -> None:
    """Drop review entries whose row is gone or whose stamp has changed since:
    the row is the sweep's again (and is recorded anew if still unreadable)."""
    column = getattr(model, policy.age_field)
    still = (select(model.id)
             .where(model.id == review.row_id, column == review.raw_value)
             .exists())
    (db.query(review)
       .filter(review.table_name == policy.table, ~still)
       .delete(synchronize_session=False))
    db.commit()


def _delete_due(db, model, policy: RetentionPolicy, due, ids) -> int:
    if not ids:
        db.commit()
        return 0

    # The delete asks again. Between choosing these rows and removing them, a
    # traveller may have saved the plan (or a moderator reopened the case);
    # deleting by id alone would take it anyway. On Postgres (production) the
    # row lock holds the answer still while dependent rows go, so a save
    # cannot land between the children going and the parent being kept.
    # SQLite ignores FOR UPDATE; there the final DELETE's re-check still keeps
    # the saved parent, but a save landing in that gap can lose its children.
    locked = [row_id for (row_id,) in
              db.query(model.id).filter(model.id.in_(ids), *due)
                .with_for_update().all()]
    if not locked:
        db.commit()
        return 0
    if policy.cascade is not None:
        policy.cascade(db, locked)
    removed = (db.query(model)
                 .filter(model.id.in_(locked), *due)
                 .delete(synchronize_session=False))
    db.commit()
    return removed


def _delete_itinerary_items(db, ids: list[int]) -> None:
    """Take generated plans' stops with them.

    An item row is only reachable through its parent, so leaving them behind
    would strand rows nothing points at and nothing can find again.
    """
    import main

    db.query(main.ItineraryItem).filter(
        main.ItineraryItem.generated_itinerary_id.in_(ids)
    ).delete(synchronize_session=False)


def _delete_report_evidence(db, ids: list[int]) -> None:
    """Take closed reports' evidence with them, so no wrapped message outlives
    the case that justified keeping it."""
    import main

    db.query(main.SafetyEvidence).filter(
        main.SafetyEvidence.report_id.in_(ids)
    ).delete(synchronize_session=False)


def _delete_photo_report_children(db, ids: list[int]) -> None:
    """A case's conversations, messages, files, notes and timeline go with
    it, and its files' objects are queued for deletion in the same commit."""
    import main

    urls = main._delete_case_children(db, ids)
    main.enqueue_media_deletion(db, urls, reason="photo_report_expired")


def _expire_epoch(db, model, policy: RetentionPolicy) -> int:
    """_expire for an epoch-seconds age (age_epoch): the cutoff is exact in
    SQL, so there is nothing to parse and nothing a batch has to keep. Oldest
    first, at most SWEEP_BATCH_SIZE, and the delete asks again."""
    column = getattr(model, policy.age_field)
    cutoff = time.time() - policy.max_age_hours * 3600
    # A NULL stamp is an age nobody can establish: kept, as in _expire.
    due = [column.isnot(None), column < cutoff]
    if policy.eligible is not None:
        due.append(policy.eligible(model))
    ids = [row_id for (row_id,) in
           db.query(model.id).filter(*due)
             .order_by(column.asc(), model.id.asc())
             .limit(SWEEP_BATCH_SIZE).all()]
    if not ids:
        db.commit()
        return 0
    if policy.cascade is not None:
        policy.cascade(db, ids)
    removed = (db.query(model).filter(model.id.in_(ids), *due)
                 .delete(synchronize_session=False))
    db.commit()
    return removed


def _parse(raw) -> datetime | None:
    if not isinstance(raw, str) or not raw:
        return None
    try:
        return datetime.fromisoformat(raw)
    except ValueError:
        # Older rows were written "YYYY-MM-DD HH:MM:SS" by strftime.
        for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d"):
            try:
                return datetime.strptime(raw, fmt)
            except ValueError:
                continue
    return None
