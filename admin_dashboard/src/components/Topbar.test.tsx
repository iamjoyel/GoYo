/**
 * The bell. Its one number is the panel's only at-a-glance signal, so what
 * these tests mostly pin is arithmetic honesty: the dot counts two
 * independent sources, and neither failing may change what the other
 * contributes. A bell that silently drops the deletion queue because the
 * cases request 500'd is worse than no bell at all, because it reads as "all
 * clear".
 */
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, useLocation } from 'react-router-dom';
import { Topbar } from './Topbar';
import { PermsContext } from './perms-context';
import type { PermsApi } from './perms-context';
import { auth } from '../auth';
import type { AdminSession } from '../auth';
import type { DeletionRequest } from '../api';

/**
 * strictApi, as in nav.test.tsx: the two calls under test are stubbed and
 * everything else -- `api.signOut()` behind the account menu, above all --
 * rejects loudly instead of reaching axios and localhost:8000.
 */
const mocks = vi.hoisted(() => ({
  getDeletionRequests: vi.fn(),
  caseAttention: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const SESSION: AdminSession = {
  user_name: 'goyo_admin',
  email: 'admin@goyo.com',
  role: 'Admin',
  token: 'test-token',
};

const req = (id: number, status: string): DeletionRequest => ({
  id,
  user: `traveller${id}`,
  email: `traveller${id}@example.com`,
  reason: 'Done with the app',
  date: '2026-12-01',
  status,
});

/**
 * The context directly rather than `PermissionsProvider`, for the reason
 * nav.test.tsx gives: the provider would fetch /me and make every test here
 * also a test of that request. Topbar reads exactly one permission.
 */
const perms = (caseView: boolean): PermsApi => ({
  me: null,
  permissions: [],
  can: p => caseView && p === 'case.view',
  role: 'super_admin',
});

/** Where the router ended up -- how a navigate() is asserted on. */
function Here() {
  const loc = useLocation();
  return <span data-testid="here">{loc.pathname + loc.search}</span>;
}

const renderTopbar = (caseView = true) => render(
  <MemoryRouter>
    <PermsContext.Provider value={perms(caseView)}>
      <Topbar toggleSidebar={() => {}} />
      <Here />
    </PermsContext.Provider>
  </MemoryRouter>,
);

const bell = () => screen.getByRole('button', { name: 'Notifications' });
const dot = () => bell().querySelector('.notif-dot');
const openBell = () => userEvent.click(bell());
const here = () => screen.getByTestId('here').textContent;

describe('the notification bell', () => {
  beforeEach(() => {
    auth.save(SESSION);
    mocks.getDeletionRequests.mockResolvedValue([]);
    mocks.caseAttention.mockResolvedValue({ new: 0, urgent: 0 });
  });

  /**
   * One dot, one number, and it is a sum: 2 pending deletions + 3 new cases
   * + 1 unsolved urgent one. The Approved row is in the fixture because the
   * deletion side counts Pending only, and a sum is the easiest place for
   * that filter to get lost.
   */
  it('counts the deletion queue and the cases together', async () => {
    mocks.getDeletionRequests.mockResolvedValue([
      req(1, 'Pending'), req(2, 'Pending'), req(3, 'Approved'),
    ]);
    mocks.caseAttention.mockResolvedValue({ new: 3, urgent: 1, total: 4 });

    renderTopbar();

    expect(await screen.findByText('6')).toHaveClass('notif-dot');
  });

  /**
   * `new` and `urgent` OVERLAP: the route counts the first by status and the
   * second by priority-and-not-solved, and "New" is not a solved status, so
   * one case that is both is in both figures. Adding them showed a single case
   * as two items wanting attention -- and it is reachable from this panel, since
   * a report reason's default priority is set on Moderation setup and at Urgent
   * every report under it opens New and Urgent together.
   *
   * The dot takes `total`, the two counted once. The ROWS keep their own
   * figures: each is the honest size of the queue its link opens, and the same
   * case legitimately appears under both reasons.
   */
  it('counts a case that is both new and urgent once', async () => {
    mocks.caseAttention.mockResolvedValue({ new: 1, urgent: 1, total: 1 });

    renderTopbar();

    expect(await screen.findByText('1')).toHaveClass('notif-dot');
    await openBell();
    expect(screen.getByText('1 item wanting attention')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /1 new case/ })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /1 urgent case/ })).toBeInTheDocument();
  });

  /**
   * A panel deployed ahead of the backend gets no `total`. It falls back to the
   * sum -- the figure this had before, so such a panel is no worse than it was,
   * and it overstates rather than understates, which is the right way round for
   * a bell: "all clear" is the one thing an unmeasured count must never say.
   */
  it('falls back to the sum when the server sends no total', async () => {
    mocks.caseAttention.mockResolvedValue({ new: 2, urgent: 1 });

    renderTopbar();

    expect(await screen.findByText('3')).toHaveClass('notif-dot');
  });

  /**
   * The route is behind require_perm("case.view"), so for an admin without
   * it the request can only ever collect a 403. Not firing it is the point;
   * the deletion count carries on exactly as before.
   */
  it('asks nothing about cases without case.view', async () => {
    mocks.getDeletionRequests.mockResolvedValue([req(1, 'Pending'), req(2, 'Pending')]);
    mocks.caseAttention.mockResolvedValue({ new: 3, urgent: 1 });

    renderTopbar(false);

    expect(await screen.findByText('2')).toHaveClass('notif-dot');
    await openBell();
    expect(mocks.caseAttention).not.toHaveBeenCalled();
    expect(dot()).toHaveTextContent('2');
    expect(screen.queryByRole('button', { name: /case/i })).not.toBeInTheDocument();
  });

  /** The regression that matters: a dead cases request must not blank the
   * queue the admin actually has to work through. */
  it('keeps the deletion count when the cases request fails', async () => {
    mocks.getDeletionRequests.mockResolvedValue([req(1, 'Pending'), req(2, 'Pending')]);
    mocks.caseAttention.mockRejectedValue(new Error('500'));

    renderTopbar();

    expect(await screen.findByText('2')).toHaveClass('notif-dot');
    await openBell();
    expect(dot()).toHaveTextContent('2');
    // Nothing invented: a failed fetch says nothing at all about cases.
    expect(screen.queryByRole('button', { name: /case/i })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: /traveller1/ })).toBeInTheDocument();
  });

  /** The mirror of it, so the independence is pinned from both sides. */
  it('keeps the case counts when the deletion request fails', async () => {
    mocks.getDeletionRequests.mockRejectedValue(new Error('500'));
    mocks.caseAttention.mockResolvedValue({ new: 3, urgent: 1 });

    renderTopbar();

    expect(await screen.findByText('4')).toHaveClass('notif-dot');
    await openBell();
    expect(dot()).toHaveTextContent('4');
    expect(screen.getByRole('button', { name: /3 new cases/ })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /1 urgent case/ })).toBeInTheDocument();
  });

  it('opens the Moderation Centre filtered to New', async () => {
    mocks.caseAttention.mockResolvedValue({ new: 3, urgent: 1 });

    renderTopbar();
    await screen.findByText('4');
    await openBell();
    await userEvent.click(screen.getByRole('button', { name: /3 new cases/ }));

    expect(here()).toBe('/moderation?status=New');
  });

  it('opens the Moderation Centre filtered to Urgent', async () => {
    mocks.caseAttention.mockResolvedValue({ new: 3, urgent: 1 });

    renderTopbar();
    await screen.findByText('4');
    await openBell();
    await userEvent.click(screen.getByRole('button', { name: /1 urgent case/ }));

    expect(here()).toBe('/moderation?priority=Urgent');
  });

  /**
   * The zero-count decision, pinned: an entry at zero is left out rather
   * than greyed. The dropdown is the dot's itemisation, and "0 new cases" is
   * both a non-event and indistinguishable from the fetch having failed.
   */
  it('leaves out a count of zero', async () => {
    mocks.caseAttention.mockResolvedValue({ new: 0, urgent: 2 });

    renderTopbar();

    expect(await screen.findByText('2')).toHaveClass('notif-dot');
    await openBell();
    expect(screen.queryByRole('button', { name: /new case/i })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: /2 urgent cases/ })).toBeInTheDocument();
  });

  it('shows no dot and says so when nothing wants attention', async () => {
    renderTopbar();

    await openBell();
    expect(dot()).toBeNull();
    expect(screen.getByText('No new notifications')).toBeInTheDocument();
  });

  /**
   * Both effects are keyed on the path, and a mount is one path. A second
   * call per mount would double every count's chance of a stale read and
   * doubles the load on two table-wide COUNT queries.
   */
  it('fetches each source once per mount', async () => {
    mocks.getDeletionRequests.mockResolvedValue([req(1, 'Pending')]);
    mocks.caseAttention.mockResolvedValue({ new: 1, urgent: 0 });

    renderTopbar();
    await screen.findByText('2');

    expect(mocks.getDeletionRequests).toHaveBeenCalledTimes(1);
    expect(mocks.caseAttention).toHaveBeenCalledTimes(1);
  });
});
