/**
 * The bell. Its one number is the panel's only at-a-glance signal, so what
 * these tests mostly pin is arithmetic honesty: a count that reads zero
 * because the request failed, or because nobody may ask, is worse than no
 * bell at all -- it reads as "all clear".
 */
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Link, MemoryRouter, useLocation } from 'react-router-dom';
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
  const { pathname, search, state } = useLocation();
  return <span data-testid="where" data-state={JSON.stringify(state)}>{pathname + search}</span>;
}

const renderBell = () => render(
  <MemoryRouter>
    <Topbar toggleSidebar={() => {}} />
    <Where />
    <Link to="/users">elsewhere</Link>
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

    /*
     * The failing poll has to actually HAPPEN. Waiting a tick proves nothing
     * -- the next poll is a minute away -- so the tab is brought back to the
     * front, which is what pollWhileVisible re-reads on.
     */
    mocks.attention.mockRejectedValue(new Error('network'));
    document.dispatchEvent(new Event('visibilitychange'));
    await waitFor(() => expect(mocks.attention).toHaveBeenCalledTimes(2));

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

  it('never says all clear before it has an answer', async () => {
    mocks.attention.mockReturnValue(new Promise(() => {}));
    mocks.attentionSeen.mockRejectedValue(new Error('network'));
    const press = userEvent.setup();
    renderBell();
    await press.click(bell());
    expect(await screen.findByText(/could not check/i)).toBeInTheDocument();
    expect(screen.queryByText(/nothing is waiting/i)).toBeNull();
    expect(screen.queryByText(/caught up/i)).toBeNull();
  });

  it('leaves the figures alone while they are being read', async () => {
    /* The mark has moved by now, so any poll can only answer "nothing new". */
    const wiped = full({ travellers: { since_seen: 0 } });
    let late: (a: AdminAttention) => void = () => {};
    mocks.attention.mockReturnValue(new Promise(r => { late = r; }));
    mocks.attentionSeen.mockResolvedValue(full());
    const press = userEvent.setup();
    renderBell();
    await press.click(bell());
    expect(await screen.findByRole('button', { name: /8 travellers joined/i })).toBeInTheDocument();

    const asked = mocks.attention.mock.calls.length;
    document.dispatchEvent(new Event('visibilitychange'));   // back to the tab
    expect(mocks.attention).toHaveBeenCalledTimes(asked);
    await act(async () => late(wiped));                      // one already out
    expect(screen.getByRole('button', { name: /8 travellers joined/i })).toBeInTheDocument();

    await press.click(bell());                               // closing resumes
    expect(mocks.attention).toHaveBeenCalledTimes(asked + 1);
  });

  it('re-reads the figures when the admin moves to another page', async () => {
    /* Acting on one page changes what another would show. */
    const press = userEvent.setup();
    renderBell();
    await waitFor(() => expect(mocks.attention).toHaveBeenCalledTimes(1));
    await press.click(screen.getByText('elsewhere'));
    await waitFor(() => expect(mocks.attention).toHaveBeenCalledTimes(2));
  });

  it.each([
    [/3 safety reports to review . 1 new/i, '/inbox?kind=report'],
    [/2 appeals to decide/i, '/inbox?kind=appeal'],
  ])('opens the Safety queue behind %s', async (name, to) => {
    const view = full({ reports: { open: 3, since_seen: 1 }, appeals: { open: 2, since_seen: 0 } });
    mocks.attention.mockResolvedValue(view);
    mocks.attentionSeen.mockResolvedValue(view);
    const press = userEvent.setup();
    renderBell();
    await press.click(bell());
    await press.click(await screen.findByRole('button', { name }));
    expect(screen.getByTestId('where').textContent).toBe(to);
    // So the Inbox drops a search typed before the link was followed.
    expect(screen.getByTestId('where')).toHaveAttribute('data-state', '{"fresh":true}');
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

  it('reads what arrived since the previous look, not since this one', async () => {
    /*
     * The suffix only exists because POST /attention/seen answers from the
     * mark as it WAS. Opening the bell is what marks it seen, so if the
     * route answered from the mark it had just written every since_seen
     * would be 0 and this sentence could never appear on screen.
     *
     * Asserted on the row's own text content rather than with a text
     * matcher: the count sits in a <strong>, so the sentence is split
     * across elements and no single text node holds all of it.
     */
    mocks.attentionSeen.mockResolvedValue(full({
      cases: { new: 5, urgent: 0, total: 5, since_seen: 3 },
      photos: { waiting: 4, since_seen: 2 },
      travellers: { since_seen: 8 },
    }));
    const press = userEvent.setup();
    renderBell();
    await waitFor(() => expect(mocks.attention).toHaveBeenCalled());
    await press.click(bell());
    await waitFor(() => expect(mocks.attentionSeen).toHaveBeenCalled());

    const cases = await screen.findByRole('button', { name: /cases to triage/i });
    await waitFor(() =>
      expect(cases).toHaveTextContent('5 new cases to triage \u00b7 3 new'));
    expect(screen.getByRole('button', { name: /waiting for review/i }))
      .toHaveTextContent('4 photos waiting for review \u00b7 2 new');
    // 8 travellers joined since the previous look -- the one group whose
    // whole sentence IS the since_seen figure.
    expect(screen.getByRole('button', { name: /joined/i }))
      .toHaveTextContent('8 travellers joined');
  });

  it('says nothing at all when a group has no since_seen to report', async () => {
    /* An admin who has never opened the bell is owed "we cannot say", and
     * the absent figure must read as silence, not as "0 new". */
    mocks.attentionSeen.mockResolvedValue(full({
      cases: { new: 2, urgent: 0, total: 2 },
      travellers: {},
      seen_at: null,
    }));
    const press = userEvent.setup();
    renderBell();
    await waitFor(() => expect(mocks.attention).toHaveBeenCalled());
    await press.click(bell());
    await waitFor(() => expect(mocks.attentionSeen).toHaveBeenCalled());

    const cases = await screen.findByRole('button', { name: /cases to triage/i });
    await waitFor(() => expect(cases).toHaveTextContent('2 new cases to triage'));
    expect(cases.textContent).not.toMatch(/new$/);

    /* And a group that DID answer, with zero: "0 new" is noise on a row that
     * already says what is waiting. The fixture's photos row carries
     * since_seen 0, which is a measurement -- it just has nothing to add. */
    expect(screen.getByRole('button', { name: /waiting for review/i }).textContent)
      .not.toContain('0 new');
    // No row for a group with nothing to say.
    expect(screen.queryByRole('button', { name: /joined/i })).toBeNull();
  });

  it('opens each page on the rows its sentence promised', async () => {
    const press = userEvent.setup();
    renderBell();
    await waitFor(() => expect(mocks.attention).toHaveBeenCalled());
    await press.click(bell());
    await press.click(await screen.findByText(/new cases to triage/i));
    expect(screen.getByTestId('where')).toHaveTextContent('/inbox?kind=case');
  });
});
