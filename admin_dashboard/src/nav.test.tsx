import { describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import { Sidebar } from './components/Sidebar';
import { PermsContext } from './components/perms-context';
import type { PermsApi } from './components/perms-context';
import { NAV, navFor } from './nav';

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
  it('lets a Moderator into casework and moderation, and nothing else', () => {
    expect(paths('moderator')).toEqual(['/support', '/safety', '/photo-review']);
  });

  it('lets a Support Agent into casework only', () => {
    expect(paths('support_agent')).toEqual(['/support']);
  });

  it('lets a Super Admin into every page', () => {
    expect(navFor('super_admin')).toEqual(NAV);
    expect(navFor('super_admin')).toHaveLength(12);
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
    expect(navFor('incident_commander')).toHaveLength(12);
  });
});

describe('the sidebar', () => {
  it('shows a Moderator their three pages and no others', () => {
    renderSidebar('moderator');

    expect(screen.getByRole('link', { name: 'Support' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Safety' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Photo review' })).toBeInTheDocument();

    for (const name of PANEL_ONLY) {
      expect(screen.queryByRole('link', { name })).not.toBeInTheDocument();
    }
  });

  /**
   * The empty-group rule. A heading with nothing under it reads as a page
   * that failed to load, which is worse than a shorter sidebar.
   */
  it('prints no heading over a group a Moderator has nothing in', () => {
    renderSidebar('moderator');

    expect(screen.queryByText('Overview')).not.toBeInTheDocument();
    expect(screen.queryByText('System')).not.toBeInTheDocument();
    expect(screen.getByText('Content')).toBeInTheDocument();
  });

  it('shows a Support Agent Support alone, under Content alone', () => {
    renderSidebar('support_agent');

    expect(screen.getAllByRole('link').map(a => a.textContent)).toEqual(['Support']);
    expect(screen.queryByText('Overview')).not.toBeInTheDocument();
    expect(screen.queryByText('System')).not.toBeInTheDocument();
    expect(screen.getByText('Content')).toBeInTheDocument();
  });

  it('shows a Super Admin all twelve entries and all three headings', () => {
    renderSidebar('super_admin');

    expect(screen.getAllByRole('link')).toHaveLength(12);
    expect(screen.getByText('Overview')).toBeInTheDocument();
    expect(screen.getByText('Content')).toBeInTheDocument();
    expect(screen.getByText('System')).toBeInTheDocument();
  });

  it('renders the same nav before /me answers as it does for a Super Admin', () => {
    expect(linkNames(null)).toEqual(linkNames('super_admin'));
  });
});
