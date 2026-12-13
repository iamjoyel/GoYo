import { describe, expect, it } from 'vitest';
import {
  ADMIN_ROLES,
  NAV_AREAS,
  ROLE_LABELS,
  can,
  canEnter,
  effectiveRole,
} from './permissions';

/**
 * A gated control is hidden until `/me` has said what this admin may do, so
 * the "I don't know yet" answer has to be the same as "no". Anything else
 * flashes a button the server would refuse.
 */
describe('can', () => {
  it('is false while the permission list is still unknown', () => {
    // Before /me answers the panel has undefined, not an empty array.
    expect(can(undefined, 'case.manage')).toBe(false);
    expect(can(null, 'case.manage')).toBe(false);
  });

  it('is false for an admin who was given no permissions at all', () => {
    expect(can([], 'case.view')).toBe(false);
  });

  it('is true only for a permission actually in the list', () => {
    // A Support Agent's three: they may work a case but not its photo.
    const agent = ['case.view', 'case.manage', 'case.message'] as const;
    expect(can([...agent], 'case.message')).toBe(true);
    expect(can([...agent], 'photo.remove')).toBe(false);
  });
});

/**
 * Mirrors `admin_roles.effective()`. The two odd answers both matter: an
 * admin who existed before roles has no role stored and must stay a Super
 * Admin, and a role string this build has never heard of must fall to the
 * least it could be rather than be trusted.
 */
describe('effectiveRole', () => {
  it('grandfathers an admin with no role as Super Admin', () => {
    // users.admin_role is NULL for every admin from before roles shipped.
    expect(effectiveRole(null)).toBe('super_admin');
    expect(effectiveRole(undefined)).toBe('super_admin');
  });

  it('treats an empty string the same as no role', () => {
    // The server checks `role == ""` too; JSON round-trips can produce it.
    expect(effectiveRole('')).toBe('super_admin');
  });

  it('keeps a role it knows', () => {
    expect(effectiveRole('moderator')).toBe('moderator');
    expect(effectiveRole('read_only')).toBe('read_only');
  });

  it('falls back to read_only for a role it does not know', () => {
    // A newer server could name a role this panel build has never seen;
    // guessing high would show controls that 403.
    expect(effectiveRole('archivist')).toBe('read_only');
  });
});

/**
 * Whether a role may ENTER an area, which is a different question from what
 * it may do inside one. The server's AccessGuardMiddleware refuses a whole
 * area outright, so a link a role cannot enter leads to a page that cannot
 * load at all -- these are the cases that decide what the nav shows.
 */
describe('canEnter', () => {
  it('lets a Moderator into casework and moderation but not the panel', () => {
    // _SELF + _CASEWORK + _MODERATION: /api/admin/stats and users would 403.
    expect(canEnter('moderator', 'casework')).toBe(true);
    expect(canEnter('moderator', 'moderation')).toBe(true);
    expect(canEnter('moderator', 'panel')).toBe(false);
  });

  it('lets a Support Agent into casework only', () => {
    // No _MODERATION: photo-review, photo-reports and safety are closed.
    expect(canEnter('support_agent', 'casework')).toBe(true);
    expect(canEnter('support_agent', 'moderation')).toBe(false);
    expect(canEnter('support_agent', 'panel')).toBe(false);
  });

  it('lets a Read-only admin into all three', () => {
    // allows() special-cases them: any GET is fine, so every page loads.
    expect(canEnter('read_only', 'panel')).toBe(true);
    expect(canEnter('read_only', 'casework')).toBe(true);
    expect(canEnter('read_only', 'moderation')).toBe(true);
  });

  it('lets a grandfathered admin with no role into all three', () => {
    expect(canEnter(null, 'panel')).toBe(true);
    expect(canEnter(null, 'casework')).toBe(true);
    expect(canEnter(null, 'moderation')).toBe(true);
  });

  it('gives an unknown role exactly what read_only gets', () => {
    // Same fallback as effectiveRole, checked through the nav table so the
    // two cannot drift apart.
    for (const area of Object.keys(NAV_AREAS) as (keyof typeof NAV_AREAS)[]) {
      expect(canEnter('archivist', area)).toBe(canEnter('read_only', area));
    }
  });
});

/**
 * The label is what an admin reads in the roles picker, so a role without
 * one would show up blank. Checking the table rather than four strings means
 * adding a fifth role fails here until it is named.
 */
describe('ROLE_LABELS', () => {
  it('names every role in ADMIN_ROLES', () => {
    for (const role of ADMIN_ROLES) {
      expect(ROLE_LABELS[role]).toBeTruthy();
    }
    expect(Object.keys(ROLE_LABELS)).toHaveLength(ADMIN_ROLES.length);
  });

  it('spells them the way the server does', () => {
    // The server sends these strings too; two spellings of one role would
    // read as two roles.
    expect(ROLE_LABELS.super_admin).toBe('Super Admin');
    expect(ROLE_LABELS.read_only).toBe('Read-only Admin');
  });
});
