/**
 * What an admin may do, as the panel understands it.
 *
 * This is a deliberate mirror of `backend/admin_roles.py`, which is the
 * source of truth: the names, their order and the labels are copied from it,
 * and a change there has to be made here too. Nothing in this file decides
 * anything -- the server refuses what it refuses whatever the panel renders.
 * The point of mirroring is honesty in the UI: the panel should not offer a
 * control, or a nav link, that the server will answer with 403.
 *
 * Two kinds of question, which the server answers in two different layers:
 *
 * 1. "May this admin take this action?" -- `can`, against the permission
 *    list `/api/admin/me` sends. The server's own check is `require_perm`
 *    on the route. Until /me answers there is no list, and an absent list
 *    reads as no: a gated control stays hidden rather than flashing into
 *    view and then being refused.
 *
 * 2. "May this admin open this page at all?" -- `canEnter`. The server's
 *    AccessGuardMiddleware matches whole AREAS of `/api/admin` through
 *    `admin_roles._RULES`, and `allows()` refuses anything it did not match
 *    for a non-super role. So an area is all-or-nothing, and showing a
 *    Moderator the Users page would not be showing them a page they merely
 *    ought to leave alone -- it is a page that cannot load.
 *
 * `NAV_AREAS` is that second layer boiled down to three buckets, which is
 * all the nav needs. It is not a re-implementation of the server's ten
 * regexes, and it should not grow into one:
 *
 * - A Moderator's rules are `_SELF + _CASEWORK + _MODERATION`: cases,
 *   support, report-categories and support-identities (GET), feedback
 *   assignees (GET), photo-review, photo-reports, safety. Nothing else --
 *   `/api/admin/stats`, users and places all 403, which is why a Moderator
 *   is absent from `panel`.
 * - A Support Agent's are `_SELF + _CASEWORK` only: no photo-review, no
 *   photo-reports, no safety.
 * - A Read-only admin is special-cased in `allows()`: ANY GET is allowed
 *   except `_READ_ONLY_DENY` (`/api/admin/support/files/*`,
 *   `/api/admin/feedback/export.csv`, `/api/admin/safety/evidence/*`). They
 *   can therefore *view* every page, which is why they appear in all three
 *   areas -- the design's "The rest of the panel ... view only" row. What
 *   they may do once inside is `can`'s business, not this table's.
 */

/** The ten permission keys, in the server's order. */
export type AdminPermission =
  | 'case.view'
  | 'case.manage'
  | 'case.message'
  | 'evidence.view'
  | 'photo.moderate'
  | 'photo.remove'
  | 'account.restrict'
  | 'account.suspend'
  | 'settings.moderation'
  | 'roles.manage';

export type AdminRole = 'super_admin' | 'moderator' | 'support_agent' | 'read_only';

/** The four roles, most powerful first, as the roles picker lists them. */
export const ADMIN_ROLES: AdminRole[] = [
  'super_admin',
  'moderator',
  'support_agent',
  'read_only',
];

/** How each role is written for an admin to read. The server's strings. */
export const ROLE_LABELS: Record<AdminRole, string> = {
  super_admin: 'Super Admin',
  moderator: 'Moderator',
  support_agent: 'Support Agent',
  read_only: 'Read-only Admin',
};

/**
 * Whether this admin holds `perm`.
 *
 * A missing list is a no, not a maybe: the panel has not heard from /me yet,
 * and a control it shows now is one the server would refuse.
 */
export const can = (
  permissions: AdminPermission[] | undefined | null,
  perm: AdminPermission,
) => !!permissions && permissions.includes(perm);

/**
 * The role an admin acts with, mirroring `admin_roles.effective()`.
 *
 * No role stored means an admin from before roles existed, and they stay a
 * Super Admin -- introducing roles was not allowed to lock anyone out. A
 * role string this build does not know (a newer server, say) drops to
 * read_only, the least it can be, rather than being taken at its word.
 */
export const effectiveRole = (role: string | null | undefined): AdminRole => {
  if (role === null || role === undefined || role === '') return 'super_admin';
  return (ADMIN_ROLES as string[]).includes(role) ? (role as AdminRole) : 'read_only';
};

/** The three areas of the panel a role is let into, or not, as a whole. */
export type NavArea = 'panel' | 'casework' | 'moderation';

/**
 * Which roles may ENTER each area. Mirrors
 * `backend/admin_roles.py::_RULES` and must be changed with it.
 */
export const NAV_AREAS: Record<NavArea, AdminRole[]> = {
  panel: ['super_admin', 'read_only'],
  casework: ['super_admin', 'moderator', 'support_agent', 'read_only'],
  moderation: ['super_admin', 'moderator', 'read_only'],
};

/** Whether `role` may open the pages in `area` at all. */
export const canEnter = (role: string | null | undefined, area: NavArea) =>
  NAV_AREAS[area].includes(effectiveRole(role));
