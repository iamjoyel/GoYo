import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import Support from './Support';
import type {
  SupportConversationDetail, SupportListResponse, SupportThreadDetail, SupportThreadSummary,
} from '../api';

const mocks = vi.hoisted(() => ({
  supportThreads: vi.fn(),
  supportThread: vi.fn(),
  supportReply: vi.fn(),
  updateSupportThread: vi.fn(),
  conversationDetail: vi.fn(),
  sendNotice: vi.fn(),
  feedbackAssignees: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const summary = (email: string, name: string): SupportThreadSummary => ({
  email,
  user_name: name,
  unread: 1,
  last_at: '2026-11-09T09:00:00',
  preview: `${name} asked something`,
  status: 'Open',
  // Required, not optional: `kind` is the discriminant the page keys every
  // row by, so a fixture that leaves it out is a fixture of a row the page
  // cannot place. The other five stay optional because only a case row has
  // meaningful values for them.
  kind: 'general',
  assignee_email: null,
});

const ANA = summary('ana@example.com', 'Ana');
const BEN = summary('ben@example.com', 'Ben');

/**
 * One case conversation of Ana's, as the list now carries it.
 *
 * `conversation_id` is required of the caller because it is the row's
 * identity: two of these differing only in their id are two different
 * conversations, and the whole point of the tests below is that the page
 * opens the right one.
 */
const caseRow = (
  over: Partial<SupportThreadSummary> & { conversation_id: number },
): SupportThreadSummary => ({
  ...summary(ANA.email, 'Ana'),
  unread: 0,
  last_at: '2026-11-09T08:00:00',
  kind: 'case',
  party: 'reporter',
  case_id: 501,
  case_ref: 'GY-000501',
  category_label: 'Nudity',
  ...over,
});

/** One case conversation as `conversationDetail(id)` answers with it. */
const convDetail = (id: number, text: string, caseOver: {
  case_ref?: string | null; case_id?: number; category_label?: string;
} = {}): SupportConversationDetail => ({
  conversation: {
    id,
    ref: `C-${id}`,
    status: 'Open',
    assignee_email: null,
    created_at: '2026-11-09T08:00:00',
    resolved_at: null,
    party: 'reporter',
    user_id: 7,
    // No address anywhere in this payload, by design: a case names a
    // traveller by account id and username.
    user_name: 'Ana',
    user_status: 'Active',
  },
  case: {
    id: caseOver.case_id ?? 501,
    case_ref: caseOver.case_ref === undefined ? 'GY-000501' : caseOver.case_ref,
    label: 'Nudity report',
    // Not nullable on the case record itself, unlike the list row's copy:
    // the server resolves it to the reason key when the category is gone.
    category_label: caseOver.category_label ?? 'Nudity',
    status: 'Under Review',
    solved: false,
    priority: 'Normal',
    assignee_email: null,
    place_name: 'Blue Lagoon',
  },
  messages: [{
    id: id * 10,
    sender: 'user',
    identity: null,
    sender_name: null,
    author_email: null,
    kind: 'text',
    text,
    created_at: '2026-11-09T08:00:00',
    read: true,
    files: [],
  }],
  notes: [],
});

const detail = (s: SupportThreadSummary, text: string): SupportThreadDetail => ({
  thread: {
    email: s.email,
    user_name: s.user_name,
    status: 'Open',
    assignee_email: null,
    resolved_at: null,
    updated_at: null,
  },
  messages: [{ sender: 'user', text, created_at: '2026-11-09T09:00:00' }],
});

const LIST: SupportListResponse = {
  threads: [ANA, BEN],
  total: 2,
  page: 1,
  page_size: 25,
  waiting: 2,
  counts: { Open: 2 },
};

/** Lets a test hold the reply in flight and release it on command. */
let releaseReply: () => void;

beforeEach(() => {
  mocks.supportThreads.mockResolvedValue(LIST);
  mocks.supportThread.mockImplementation((email: string) =>
    Promise.resolve(email === ANA.email
      ? detail(ANA, 'Ana: my booking is wrong')
      : detail(BEN, 'Ben: I cannot sign in')));
  mocks.supportReply.mockImplementation(
    () => new Promise<{ status: string }>(resolve => {
      releaseReply = () => resolve({ status: 'ok' });
    }));
  mocks.conversationDetail.mockImplementation((id: number) =>
    Promise.resolve(convDetail(id, `Ana: about conversation ${id}`)));
  mocks.feedbackAssignees.mockResolvedValue([]);
});

const replyBox = () => screen.getByPlaceholderText(/reply/i);

/**
 * The reported race. Ana's conversation is open, a reply to her is sent, and
 * the admin moves to Ben before it completes. The reply itself is Ana's --
 * that is who it was written for -- but everything the completion then did
 * to the pane belonged to Ben.
 */
describe('replying while moving between conversations', () => {
  it('leaves Ben on screen when Ana’s reply completes', async () => {
    const press = userEvent.setup();
    render(<Support />);

    // Ana opens automatically as the first thread.
    expect(await screen.findByText(/my booking is wrong/i)).toBeInTheDocument();

    await press.type(replyBox(), 'Looking into it');
    await press.click(screen.getByRole('button', { name: /^send$/i }));
    await waitFor(() => expect(mocks.supportReply).toHaveBeenCalledWith(
      ANA.email, 'Looking into it'));

    // Move to Ben while Ana's reply is still in flight.
    await press.click(screen.getByText('Ben'));
    expect(await screen.findByText(/cannot sign in/i)).toBeInTheDocument();

    releaseReply();

    // Ana's transcript must not reappear over Ben's.
    await waitFor(() => expect(mocks.supportThreads).toHaveBeenCalledTimes(2));
    expect(screen.getByText(/cannot sign in/i)).toBeInTheDocument();
    expect(screen.queryByText(/my booking is wrong/i)).not.toBeInTheDocument();
  });

  it('shows the transcript and the recipient as the same person', async () => {
    const press = userEvent.setup();
    render(<Support />);
    await screen.findByText(/my booking is wrong/i);

    await press.type(replyBox(), 'Looking into it');
    await press.click(screen.getByRole('button', { name: /^send$/i }));
    await waitFor(() => expect(mocks.supportReply).toHaveBeenCalled());
    await press.click(screen.getByText('Ben'));
    await screen.findByText(/cannot sign in/i);
    releaseReply();
    await waitFor(() => expect(mocks.supportThreads).toHaveBeenCalledTimes(2));

    // Whoever the pane is showing is who the next reply reaches.
    const shownAddress = screen.getByText(BEN.email);
    expect(shownAddress).toBeInTheDocument();
    expect(screen.queryByText(ANA.email)).not.toBeInTheDocument();

    await press.type(replyBox(), 'Try a password reset');
    await press.click(screen.getByRole('button', { name: /^send$/i }));
    await waitFor(() => expect(mocks.supportReply).toHaveBeenLastCalledWith(
      BEN.email, 'Try a password reset'));
  });

  it('does not wipe a reply being typed to the next traveller', async () => {
    const press = userEvent.setup();
    render(<Support />);
    await screen.findByText(/my booking is wrong/i);

    await press.type(replyBox(), 'Looking into it');
    await press.click(screen.getByRole('button', { name: /^send$/i }));
    await waitFor(() => expect(mocks.supportReply).toHaveBeenCalled());

    await press.click(screen.getByText('Ben'));
    await screen.findByText(/cannot sign in/i);
    await press.type(replyBox(), 'Half an answer for Ben');

    releaseReply();
    await waitFor(() => expect(mocks.supportThreads).toHaveBeenCalledTimes(2));

    expect(replyBox()).toHaveValue('Half an answer for Ben');
  });

  it('still clears the box and refreshes when you have not moved', async () => {
    const press = userEvent.setup();
    render(<Support />);
    await screen.findByText(/my booking is wrong/i);

    await press.type(replyBox(), 'Looking into it');
    await press.click(screen.getByRole('button', { name: /^send$/i }));
    await waitFor(() => expect(mocks.supportReply).toHaveBeenCalled());

    releaseReply();

    await waitFor(() => expect(replyBox()).toHaveValue(''));
    // The transcript is re-asked for, so the sent message appears.
    await waitFor(() => expect(mocks.supportThread).toHaveBeenCalledTimes(2));
  });
});

describe('a late transcript', () => {
  it('cannot draw itself under another conversation’s name', async () => {
    // Ana's load is held open; the admin moves to Ben; Ana's answer arrives.
    let releaseAna: (d: SupportThreadDetail) => void = () => {};
    mocks.supportThread.mockImplementation((email: string) => {
      if (email === ANA.email) {
        return new Promise<SupportThreadDetail>(resolve => {
          releaseAna = resolve;
        });
      }
      return Promise.resolve(detail(BEN, 'Ben: I cannot sign in'));
    });

    const press = userEvent.setup();
    render(<Support />);
    await screen.findByText('Ben');

    await press.click(screen.getByText('Ben'));
    expect(await screen.findByText(/cannot sign in/i)).toBeInTheDocument();

    releaseAna(detail(ANA, 'Ana: my booking is wrong'));

    await waitFor(() => expect(screen.getByText(/cannot sign in/i)).toBeInTheDocument());
    expect(screen.queryByText(/my booking is wrong/i)).not.toBeInTheDocument();
    expect(screen.queryByText(ANA.email)).not.toBeInTheDocument();
  });
});

// ── Case conversations in the same inbox ────────────────────────────────────

/** Ana's general thread and two of her case conversations, newest first. */
const ANA_CASE_A = caseRow({
  conversation_id: 11, case_id: 501, case_ref: 'GY-000501',
  category_label: 'Nudity', preview: 'Ana: about the first case',
});
const ANA_CASE_B = caseRow({
  conversation_id: 22, case_id: 502, case_ref: 'GY-000502',
  category_label: 'Violence', preview: 'Ana: about the second case',
});

const listOf = (threads: SupportThreadSummary[]): SupportListResponse => ({
  threads,
  total: threads.length,
  page: 1,
  page_size: 25,
  waiting: 0,
  counts: { Open: threads.length },
});

describe('the scope the inbox asks for', () => {
  it('asks for every kind by default', async () => {
    render(<Support />);
    await waitFor(() => expect(mocks.supportThreads).toHaveBeenCalled());
    // The server's own default is `general`, so a panel that sends nothing
    // sees half its inbox. This page opts in.
    expect(mocks.supportThreads).toHaveBeenCalledWith(
      expect.objectContaining({ kind: 'all' }));
  });

  it('sends the kind the filter names', async () => {
    const press = userEvent.setup();
    render(<Support />);
    await screen.findByText(/my booking is wrong/i);

    await press.selectOptions(screen.getByLabelText(/filter by kind/i), 'case');
    await waitFor(() => expect(mocks.supportThreads).toHaveBeenLastCalledWith(
      expect.objectContaining({ kind: 'case' })));

    await press.selectOptions(screen.getByLabelText(/filter by kind/i), 'general');
    await waitFor(() => expect(mocks.supportThreads).toHaveBeenLastCalledWith(
      expect.objectContaining({ kind: 'general' })));
  });
});

/**
 * The bug this task exists to fix.
 *
 * One traveller is now up to three rows -- their general thread and one
 * conversation per case they are a party to -- and every one of them carries
 * the same address. A list keyed by address collapses the three into one row
 * that opens one thing; a list keyed by `conversation_id ?? email` would open
 * the right things only until an address looked like a number.
 */
describe('one traveller, three rows', () => {
  beforeEach(() => {
    mocks.supportThreads.mockResolvedValue(listOf([ANA, ANA_CASE_A, ANA_CASE_B]));
  });

  it('renders all three and opens the right one from each', async () => {
    const press = userEvent.setup();
    render(<Support />);

    // The general thread is first, so it is the one that auto-opens.
    expect(await screen.findByText(/my booking is wrong/i)).toBeInTheDocument();
    expect(mocks.supportThread).toHaveBeenCalledWith(ANA.email);

    // Three rows, all of them Ana's. Counted inside the list itself: the
    // open conversation's pane says "Ana" as well, and the claim here is
    // about the list collapsing three rows into one, which it used to.
    const list = screen.getByText('Ana asked something').closest('.panel-scroll');
    expect(list?.querySelectorAll('button')).toHaveLength(3);
    expect(within(list as HTMLElement).getAllByText('Ana')).toHaveLength(3);
    expect(screen.getByText('Ana: about the first case')).toBeInTheDocument();
    expect(screen.getByText('Ana: about the second case')).toBeInTheDocument();

    await press.click(screen.getByText('Ana: about the first case'));
    expect(await screen.findByText(/about conversation 11/i)).toBeInTheDocument();

    await press.click(screen.getByText('Ana: about the second case'));
    expect(await screen.findByText(/about conversation 22/i)).toBeInTheDocument();

    // Two different conversations, fetched by their own ids -- not one id
    // twice, and not the address for either.
    const ids = mocks.conversationDetail.mock.calls.map(call => call[0]);
    expect(ids).toEqual([11, 22]);
    expect(new Set(ids).size).toBe(2);
    expect(mocks.supportThread).toHaveBeenCalledTimes(1);
  });

  it('opens the general thread again after a case row', async () => {
    const press = userEvent.setup();
    render(<Support />);
    await screen.findByText(/my booking is wrong/i);

    await press.click(screen.getByText('Ana: about the first case'));
    await screen.findByText(/about conversation 11/i);
    // The general row's own preview is what identifies it in the list; all
    // three rows read "Ana" above it.
    await press.click(screen.getByText('Ana asked something'));

    expect(await screen.findByText(/my booking is wrong/i)).toBeInTheDocument();
    expect(mocks.supportThread).toHaveBeenLastCalledWith(ANA.email);
    expect(screen.queryByText(/about conversation 11/i)).not.toBeInTheDocument();
  });
});

describe('a case row on screen', () => {
  it('shows its case reference and category as chips', async () => {
    mocks.supportThreads.mockResolvedValue(listOf([ANA_CASE_A]));
    render(<Support />);
    await screen.findByText(/about conversation 11/i);

    expect(screen.getAllByText('GY-000501').length).toBeGreaterThan(0);
    expect(screen.getAllByText('Nudity').length).toBeGreaterThan(0);
  });

  it('falls back to the case id when there is no reference', async () => {
    // A report filed before cases had references. An empty chip would say
    // the conversation is about nothing.
    const noRef = caseRow({
      conversation_id: 33, case_id: 77, case_ref: null,
      category_label: null, preview: 'Ana: an old report',
    });
    mocks.supportThreads.mockResolvedValue(listOf([noRef]));
    mocks.conversationDetail.mockImplementation((id: number) =>
      Promise.resolve(convDetail(id, `Ana: about conversation ${id}`,
        { case_id: 77, case_ref: null, category_label: 'other' })));

    render(<Support />);
    await screen.findByText(/about conversation 33/i);

    expect(screen.getAllByText('#77').length).toBeGreaterThan(0);
    expect(screen.queryByText('GY-000501')).not.toBeInTheDocument();
    // `category_label` is nullable on the row too, and says so rather than
    // rendering a second empty chip beside the first.
    expect(screen.getAllByText('No category').length).toBeGreaterThan(0);
  });
});

/**
 * The rule that makes step 2 worth doing.
 *
 * Reply, resolve and assign all address a thread by the traveller's email.
 * A case conversation is addressed by its id and its detail is not even told
 * the address, so calling any of those three with a case row open would
 * either 404 or -- worse -- act on the traveller's *general* thread instead.
 */
describe('with a case conversation open', () => {
  beforeEach(() => {
    // A case row first, so nothing in this test has any reason to reach for
    // an address-keyed route.
    mocks.supportThreads.mockResolvedValue(listOf([ANA_CASE_A, ANA]));
  });

  it('calls no by-address route and hides the general-thread controls', async () => {
    render(<Support />);
    // The first row auto-opens, and it is a case conversation.
    expect(await screen.findByText(/about conversation 11/i)).toBeInTheDocument();
    expect(mocks.conversationDetail).toHaveBeenCalledWith(11);

    expect(mocks.supportThread).not.toHaveBeenCalled();
    expect(mocks.supportReply).not.toHaveBeenCalled();
    expect(mocks.updateSupportThread).not.toHaveBeenCalled();

    // The controls that would send one are not on screen to be clicked.
    expect(screen.queryByPlaceholderText(/reply/i)).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^send$/i })).not.toBeInTheDocument();
    // Anchored: the header's status segment has a "Resolved (0)" chip, which
    // filters the list and is nothing to do with resolving this conversation.
    expect(screen.queryByRole('button', { name: /^(resolve|reopen)$/i })).not.toBeInTheDocument();
    expect(screen.queryByLabelText(/assign this conversation/i)).not.toBeInTheDocument();
  });

  it('never shows the traveller’s address, which the case payload omits', async () => {
    render(<Support />);
    await screen.findByText(/about conversation 11/i);
    expect(screen.queryByText(ANA.email)).not.toBeInTheDocument();
  });
});
