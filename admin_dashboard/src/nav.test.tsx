import { describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import { Sidebar } from './components/Sidebar';
import { PermsContext } from './components/perms-context';
import type { PermsApi } from './components/perms-context';
import { NAV, navFor, titleFor } from './nav';

/**
 * Sidebar's Log out button calls `api.signOut()`. Nothing here clicks it, but
 * an unstubbed api is how a component test quietly reaches localhost:8000 --
 * strictApi makes any call that is not listed fail loudly instead.
 */
const mocks = vi.hoisted(() => ({ signOut: vi.fn() }));

vi.mock('./api', async importOriginal => {
  const actual = await importOriginal<typeof import('./api')>();
  const { strictApi } = await import('./test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

/**
 * The context directly, not `PermissionsProvider`: the provider would fetch
 * /me, which would make every test here also a test of that request. The nav
 * gate reads one field, so one field is what these tests supply.
 */
const perms = (role: string | null): PermsApi => ({
  me: null, permissions: [], can: () => false, role,
});

const renderSidebar = (role: string | null) => render(
  <MemoryRouter>
    <PermsContext.Provider value={perms(role)}>
      <Sidebar isOpen onClose={() => {}} />
    </PermsContext.Provider>
  </MemoryRouter>,
);

/** The sidebar's nav links, in order, for a role -- then torn down again. */
const linkNames = (role: string | null): string[] => {
  const view = renderSidebar(role);
  const names = screen.getAllByRole('link').map(a => a.textContent ?? '');
  view.unmount();
  return names;
};

const paths = (role: string | null) => navFor(role).map(item => item.path);

const PANEL_ONLY = [
  'Dashboard', 'Users', 'Analytics', 'Coins', 'Deletion Requests',
  'Content Manager', 'Locations', 'Feedback', 'Settings',
];

describe('navFor', () => {
  /**
   * Moderation setup is in the list because its area is `casework`, not
   * `moderation`: the page reads GET /api/admin/report-categories and
   * /support-identities, both of which `_CASEWORK` opens to a Moderator. Its
   * writes are a Super Admin's, which is `can`'s business inside the page --
   * not this gate's, which only answers whether the page can load at all.
   */
  it('lets a Moderator into casework and moderation, and nothing else', () => {
    expect(paths('moderator')).toEqual([
      '/support', '/safety', '/photo-review', '/moderation', '/settings/moderation',
    ]);
  });

  it('lets a Support Agent into casework only', () => {
    expect(paths('support_agent')).toEqual(['/support', '/moderation', '/settings/moderation']);
  });

  it('lets a Super Admin into every page', () => {
    expect(navFor('super_admin')).toEqual(NAV);
    expect(navFor('super_admin')).toHaveLength(14);
  });

  /**
   * The anti-flicker guarantee, and the reason this test exists: `role` is
   * null until /me answers, and the overwhelmingly common admin is a
   * grandfathered Super Admin, so the full nav must be what shows meanwhile.
   * Tidying the null case into a deny would make nearly every admin watch
   * their sidebar appear a beat late.
   */
  it('shows everything before /me answers', () => {
    expect(navFor(null)).toEqual(navFor('super_admin'));
    expect(navFor(undefined)).toEqual(navFor('super_admin'));
  });

  it('treats a role string this build does not know as read-only', () => {
    expect(navFor('incident_commander')).toEqual(navFor('read_only'));
    expect(navFor('incident_commander')).toHaveLength(14);
  });
});

describe('titleFor', () => {
  it('gives an exact path the title it carries, where one is spelled out', () => {
    expect(titleFor('/analytics')).toBe('Analytics & Reports');
  });

  it('falls back to the sidebar label where the two should match', () => {
    expect(titleFor('/support')).toBe('Support');
  });

  /**
   * Moderation setup sits under /settings, which carries no `prefix`, so the
   * exact entry is what heads it. Were /settings ever given one, the exact
   * match is still tried first and this would not change.
   */
  it('heads the moderation lists page itself, not the Settings page it sits under', () => {
    expect(titleFor('/settings/moderation')).toBe('Moderation setup');
    expect(titleFor('/settings')).toBe('Settings');
  });

  it('heads the Moderation Centre, and one case under it, the same way', () => {
    expect(titleFor('/moderation')).toBe('Moderation Centre');
    expect(titleFor('/moderation/42')).toBe('Moderation Centre');
  });

  /**
   * The test a naive `startsWith` fails. `/moderationx` is a different word,
   * not a path inside the Moderation Centre, so it must stay unknown: a
   * prefix only counts when the next character is a `/`.
   */
  it('does not take a longer word as a path under the entry', () => {
    expect(titleFor('/moderationx')).toBe('Not found');
  });

  /**
   * `prefix` is opt-in, and this is what that buys. `/users` does not set it,
   * so `/users/42` is as unknown as a path nobody registered -- which is
   * honest, because App.tsx registers no route there either.
   */
  it('answers "Not found" for an unknown path, and under an entry without prefix', () => {
    expect(titleFor('/nope')).toBe('Not found');
    expect(titleFor('/users/42')).toBe('Not found');
  });

  /**
   * The Dashboard sits at '/', which is a prefix of literally every path. It
   * has no `prefix` flag, so it must not head the whole panel -- and the
   * `/`-bounded check must not quietly make it match either, which it would
   * if the boundary were tested as `path + '/'` against a '/' path.
   */
  it('does not let the Dashboard at "/" swallow every other path', () => {
    expect(titleFor('/')).toBe('Dashboard');
    expect(titleFor('/nope')).toBe('Not found');
    expect(titleFor('/users/42')).toBe('Not found');
  });
});

describe('the sidebar', () => {
  it('shows a Moderator their five pages and no others', () => {
    renderSidebar('moderator');

    expect(screen.getByRole('link', { name: 'Support' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Safety' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Photo review' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Moderation Centre' })).toBeInTheDocument();
    // The lists a Moderator may read but not change. Hiding the link would
    // hide a page that loads perfectly well for them.
    expect(screen.getByRole('link', { name: 'Moderation setup' })).toBeInTheDocument();

    for (const name of PANEL_ONLY) {
      expect(screen.queryByRole('link', { name })).not.toBeInTheDocument();
    }
  });

  /**
   * The empty-group rule. A heading with nothing under it reads as a page
   * that failed to load, which is worse than a shorter sidebar. Overview is
   * the group a Moderator has nothing in; System is no longer one, since
   * Moderation setup sits there.
   */
  it('prints no heading over a group a Moderator has nothing in', () => {
    renderSidebar('moderator');

    expect(screen.queryByText('Overview')).not.toBeInTheDocument();
    expect(screen.getByText('Content')).toBeInTheDocument();
    expect(screen.getByText('System')).toBeInTheDocument();
  });

  it('shows a Support Agent their casework pages, under Content and System', () => {
    renderSidebar('support_agent');

    expect(screen.getAllByRole('link').map(a => a.textContent)).toEqual([
      'Support', 'Moderation Centre', 'Moderation setup',
    ]);
    expect(screen.queryByText('Overview')).not.toBeInTheDocument();
    expect(screen.getByText('Content')).toBeInTheDocument();
    expect(screen.getByText('System')).toBeInTheDocument();
  });

  it('shows a Super Admin all fourteen entries and all three headings', () => {
    renderSidebar('super_admin');

    expect(screen.getAllByRole('link')).toHaveLength(14);
    expect(screen.getByText('Overview')).toBeInTheDocument();
    expect(screen.getByText('Content')).toBeInTheDocument();
    expect(screen.getByText('System')).toBeInTheDocument();
  });

  it('renders the same nav before /me answers as it does for a Super Admin', () => {
    expect(linkNames(null)).toEqual(linkNames('super_admin'));
  });
});
