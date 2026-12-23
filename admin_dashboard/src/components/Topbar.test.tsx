/**
 * The bell. Its one number is the panel's only at-a-glance signal, so what
 * these tests mostly pin is arithmetic honesty: a count that reads zero
 * because the request failed, or because nobody may ask, is worse than no
 * bell at all -- it reads as "all clear".
 */
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, useLocation } from 'react-router-dom';
import { Topbar } from './Topbar';
import { auth } from '../auth';
import type { AdminSession } from '../auth';
import type { AdminAttention } from '../api';

const mocks = vi.hoisted(() => ({
  attention: vi.fn(),
  attentionSeen: vi.fn(),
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

/** A Super Admin's view: every group present. */
const full = (over: Partial<AdminAttention> = {}): AdminAttention => ({
  dot: 7,
  cases: { new: 2, urgent: 1, total: 2, since_seen: 1 },
  support: { unread: 1 },
  photos: { waiting: 3, since_seen: 0 },
  feedback: { new: 1, since_seen: 1 },
  deletions: { pending: 0, since_seen: 0 },
  travellers: { since_seen: 8 },
  seen_at: '2026-12-23T14:20:00',
  ...over,
});

/** A Support Agent's: the server sends only what that role could open. */
const agentView: AdminAttention = {
  dot: 3,
  cases: { new: 2, urgent: 0, total: 2 },
  support: { unread: 1 },
  seen_at: null,
};

function Where() {
  return <span data-testid="where">{useLocation().pathname + useLocation().search}</span>;
}

const renderBell = () => render(
  <MemoryRouter>
    <Topbar toggleSidebar={() => {}} />
    <Where />
  </MemoryRouter>,
);

const bell = () => screen.getByRole('button', { name: /notifications/i });

beforeEach(() => {
  auth.save(SESSION);
  mocks.attention.mockResolvedValue(full());
  mocks.attentionSeen.mockImplementation(() =>
    Promise.resolve(full({ cases: { new: 2, urgent: 1, total: 2, since_seen: 0 },
                           travellers: { since_seen: 0 } })));
});

describe('the notification bell', () => {
  it('shows the one number the server counted, and does not add to it', async () => {
    renderBell();
    // 7 is the server's `dot`. The panel must not re-derive it: `new` and
    // `urgent` OVERLAP, and travellers are deliberately outside it.
    expect(await screen.findByText('7')).toBeInTheDocument();
  });

  it('draws no row for a group this role was not sent', async () => {
    mocks.attention.mockResolvedValue(agentView);
    mocks.attentionSeen.mockResolvedValue(agentView);
    const press = userEvent.setup();
    renderBell();
    await waitFor(() => expect(mocks.attention).toHaveBeenCalled());
    await press.click(bell());

    expect(await screen.findByText(/new cases to triage/i)).toBeInTheDocument();
    expect(screen.getByText(/waiting for a reply/i)).toBeInTheDocument();
    // Absent groups, not zeroed ones: a Support Agent sent to /feedback or
    // /users collects a 403, so a row promising either cannot be clicked.
    expect(screen.queryByText(/feedback/i)).toBeNull();
    expect(screen.queryByText(/joined/i)).toBeNull();
    expect(screen.queryByText(/waiting for review/i)).toBeNull();
  });

  it('leaves out a count of zero rather than greying it', async () => {
    const press = userEvent.setup();
    renderBell();
    await waitFor(() => expect(mocks.attention).toHaveBeenCalled());
    await press.click(bell());
    // deletions.pending is 0 in the fixture: "0 to review" is
    // indistinguishable from the request having failed.
    expect(screen.queryByText(/account deletion/i)).toBeNull();
  });

  it('keeps the last good figures when a poll fails', async () => {
    renderBell();
    expect(await screen.findByText('7')).toBeInTheDocument();

    mocks.attention.mockRejectedValue(new Error('network'));
    // A failed read is not news that everything is clear.
    await new Promise(r => setTimeout(r, 0));
    expect(screen.getByText('7')).toBeInTheDocument();
  });

  it('shows nothing at all before the first answer arrives', async () => {
    mocks.attention.mockReturnValue(new Promise(() => {}));
    renderBell();
    // No dot, and above all not a zero: nothing has been measured yet.
    expect(screen.queryByText('0')).toBeNull();
    expect(bell()).toBeInTheDocument();
  });

  it('marks the bell read on opening, and takes that answer', async () => {
    const press = userEvent.setup();
    renderBell();
    await waitFor(() => expect(mocks.attention).toHaveBeenCalled());

    await press.click(bell());
    await waitFor(() => expect(mocks.attentionSeen).toHaveBeenCalledTimes(1));
    // The fresh view replaces the old: the rows now say nothing is new.
    await waitFor(() =>
      expect(screen.queryByText(/traveller.*joined/i)).toBeNull());

    // Closing marks nothing.
    await press.click(bell());
    expect(mocks.attentionSeen).toHaveBeenCalledTimes(1);
  });

  /*
   * NOT YET TESTED, because it is not yet true: the "n new" suffix the rows
   * can render is unreachable in the real panel. Opening the bell is what
   * marks it seen, and POST /attention/seen answers with the counts already
   * measured against the NEW mark -- so every since_seen is 0 by the time
   * the rows are on screen, and an admin can never read what arrived since
   * they last looked.
   *
   * The fix is in the route, not here: compute the answer from the OLD mark,
   * then store the new one. A test for the suffix belongs with that change.
   */

  it('opens each page on the rows its sentence promised', async () => {
    const press = userEvent.setup();
    renderBell();
    await waitFor(() => expect(mocks.attention).toHaveBeenCalled());
    await press.click(bell());
    await press.click(await screen.findByText(/new cases to triage/i));
    expect(screen.getByTestId('where')).toHaveTextContent('/moderation?status=New');
  });
});
