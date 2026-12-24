import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import Support from './Support';
import type {
  CaseFileMeta, CaseMessage, CaseNote, CasePriority, CaseStatus,
  SupportConversationDetail,
  SupportIdentity, SupportListResponse, SupportThreadDetail, SupportThreadSummary,
} from '../api';
import { PermsContext } from '../components/perms-context';
import type { PermsApi } from '../components/perms-context';
import { ToastContext } from '../components/toast-context';
import type { AdminPermission } from '../lib/permissions';

const mocks = vi.hoisted(() => ({
  supportThreads: vi.fn(),
  supportThread: vi.fn(),
  supportReply: vi.fn(),
  updateSupportThread: vi.fn(),
  conversationDetail: vi.fn(),
  updateConversation: vi.fn(),
  sendConversationMessage: vi.fn(),
  addConversationNote: vi.fn(),
  addGeneralNote: vi.fn(),
  supportIdentities: vi.fn(),
  uploadSupportFile: vi.fn(),
  supportFileBlob: vi.fn(),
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
  // The four the case panel reads. Defaulted rather than required, so every
  // fixture above goes on describing a case nobody has picked up yet.
  status?: CaseStatus; priority?: CasePriority;
  assignee_email?: string | null; place_name?: string | null;
  /** The report deleted under the conversation: `case` is then null, which
   *  is a case that cannot be linked to rather than one with blank fields. */
  gone?: boolean;
  /** Reported as explicit or hateful: the evidence tiles warn first. */
  sensitive?: boolean;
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
  case: caseOver.gone ? null : {
    id: caseOver.case_id ?? 501,
    case_ref: caseOver.case_ref === undefined ? 'GY-000501' : caseOver.case_ref,
    label: 'Nudity report',
    // Not nullable on the case record itself, unlike the list row's copy:
    // the server resolves it to the reason key when the category is gone.
    category_label: caseOver.category_label ?? 'Nudity',
    status: caseOver.status ?? 'Under Review',
    solved: false,
    priority: caseOver.priority ?? 'Normal',
    assignee_email: caseOver.assignee_email ?? null,
    place_name: caseOver.place_name === undefined ? 'Blue Lagoon' : caseOver.place_name,
    sensitive: caseOver.sensitive ?? false,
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

/** The same conversation after a Resolve, as `updateConversation` answers:
 *  the whole view, with the conversation's own status moved -- never the
 *  case's, which has a status of its own. */
const resolvedConv = (id: number): SupportConversationDetail => {
  const base = convDetail(id, `Ana: about conversation ${id}`);
  return {
    ...base,
    conversation: {
      ...base.conversation, status: 'Resolved', resolved_at: '2026-11-09T10:00:00',
    },
  };
};

/** One case file as `_admin_file` sends it: a traveller's, still there. */
const travellerFile = (ref: string): CaseFileMeta => ({
  ref,
  uploader: 'traveller',
  content_type: 'image/jpeg',
  bytes: 2048,
  width: 800,
  height: 600,
  created_at: '2026-11-09T09:00:00',
  deleted: false,
});

const detail = (
  s: SupportThreadSummary, text: string, files: CaseFileMeta[] = [],
): SupportThreadDetail => ({
  thread: {
    email: s.email,
    user_name: s.user_name,
    status: 'Open',
    assignee_email: null,
    resolved_at: null,
    updated_at: null,
  },
  messages: [{ id: 1, sender: 'user', text, created_at: '2026-11-09T09:00:00', files }],
  // The by-address answer carries this; an empty list is the server saying
  // there are none, which is a different thing from not mentioning them.
  notes: [],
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

/** A sender name, as `/api/admin/support-identities` answers with one. */
const identityRow = (
  key: string, display_name: string, over: Partial<SupportIdentity> = {},
): SupportIdentity => ({
  key,
  display_name,
  enabled: true,
  is_default: false,
  sort_order: 0,
  seeded: false,
  created_at: '2026-11-01T00:00:00',
  updated_at: null,
  ...over,
});

/**
 * The three the Moderation Centre's tests use, and for the same reasons: one
 * marked default, one more that is switched on, and one retired. A retired
 * name must never be offered -- `_usable_identity` answers 400 for it, so
 * offering it would be offering a message that cannot send.
 */
const IDENTITIES = [
  identityRow('goyo_support', 'GoYo Chat Support', { is_default: true, seeded: true }),
  identityRow('safety_team', 'GoYo Safety Team'),
  identityRow('retired_desk', 'Retired Desk', { enabled: false }),
];

/** What `sendConversationMessage` answers with: the message alone. */
const sentMessage = (id: number, text: string): CaseMessage => ({
  id,
  sender: 'support',
  identity: 'goyo_support',
  sender_name: 'GoYo Chat Support',
  author_email: 'admin@goyo.com',
  kind: 'text',
  text,
  created_at: '2026-11-09T10:00:00',
  read: false,
  files: [],
});

const noteRow = (text: string): CaseNote => ({
  id: 9, author_email: 'admin@goyo.com', text, created_at: '2026-11-09T10:00:00',
});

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
  mocks.supportIdentities.mockResolvedValue(IDENTITIES);
  mocks.sendConversationMessage.mockImplementation((id: number) =>
    Promise.resolve(sentMessage(id * 100, 'Sent.')));
  // The whole conversation view, which is what this route answers with --
  // there is nothing to unwrap and nothing for a caller to patch.
  mocks.updateConversation.mockImplementation((id: number) =>
    Promise.resolve(resolvedConv(id)));
  mocks.addConversationNote.mockImplementation((_id: number, text: string) =>
    Promise.resolve(noteRow(text)));
  mocks.addGeneralNote.mockImplementation((_email: string, text: string) =>
    Promise.resolve(noteRow(text)));
  // A token per picture, so the tokens a message claims can be traced back to
  // what was attached, and in which order.
  mocks.uploadSupportFile.mockImplementation((picked: File) =>
    Promise.resolve({ file_token: `tok-${picked.name}`, width: 90, height: 60, bytes: 16 }));
});

/**
 * The page with a router and nothing else.
 *
 * Most tests here render no perms provider at all, on purpose -- `can()` is
 * then false for everything, which is what lets them assert that a composer
 * or a Resolve is absent. The router is not optional in the same way: the
 * case panel links into the Moderation Centre, and react-router's `Link`
 * throws outside a `Router` rather than rendering a plain anchor.
 */
const renderBare = () => render(<MemoryRouter><Support /></MemoryRouter>);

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
    renderWith();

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
    renderWith();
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
    renderWith();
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
    renderWith();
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
    renderBare();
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
    renderBare();
    await waitFor(() => expect(mocks.supportThreads).toHaveBeenCalled());
    // The server's own default is `general`, so a panel that sends nothing
    // sees half its inbox. This page opts in.
    expect(mocks.supportThreads).toHaveBeenCalledWith(
      expect.objectContaining({ kind: 'all' }));
  });

  it('sends the kind the filter names', async () => {
    const press = userEvent.setup();
    renderBare();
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
    renderBare();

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
    renderBare();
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
    renderBare();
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

    renderBare();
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
    renderBare();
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
    renderBare();
    await screen.findByText(/about conversation 11/i);
    expect(screen.queryByText(ANA.email)).not.toBeInTheDocument();
  });
});

// ── Writing back, on either kind ────────────────────────────────────────────

/**
 * What an admin needs before any of the controls below exist.
 *
 * Most of the tests above render the page with no provider at all, so
 * `can()` is false for everything -- which is why they can go on asserting
 * that a case row has no composer and no Resolve: every write control on
 * this page, on either kind of conversation, is gated on the permission its
 * route requires (`case.message` to write, `case.manage` to resolve or
 * assign). A test about writing has to grant them, which is why the
 * reply-draft ones above use this helper.
 */
const CASEWORK: AdminPermission[] = ['case.view', 'case.manage', 'case.message'];

const renderWith = (over: { permissions?: AdminPermission[]; role?: string | null } = {}) => {
  const permissions = over.permissions ?? CASEWORK;
  const toasts = { success: vi.fn(), error: vi.fn() };
  const perms: PermsApi = {
    me: null,
    permissions,
    can: perm => permissions.includes(perm),
    // null is what /me has not answered yet, and the default here, so a test
    // about any particular role has to name it. `effectiveRole(null)` is
    // 'super_admin' -- the admins from before roles are grandfathered -- but
    // the page does not read it that way for its broadcast composer: see
    // 'is not there before /me has answered'.
    role: over.role ?? null,
  };
  const view = render(
    <MemoryRouter>
      <PermsContext.Provider value={perms}>
        <ToastContext.Provider value={toasts}>
          <Support />
        </ToastContext.Provider>
      </PermsContext.Provider>
    </MemoryRouter>,
  );
  return { ...view, toasts };
};

const sendButton = () => screen.getByRole('button', { name: /^send$/i });
const attachLabel = () => screen.getByLabelText(/attach a picture/i);
const png = (name: string) => new File(['not really a png'], name, { type: 'image/png' });
/** The sender picker, once the identities have landed. */
const senderReady = () => waitFor(() =>
  expect(screen.getByRole('option', { name: 'GoYo Chat Support' })).toBeInTheDocument());

/**
 * The quietly-wrong-route family, which is what this change is about.
 *
 * Every by-address route would *succeed* with a case conversation open: a
 * reply would land in the traveller's general thread under a case it answers,
 * and a Resolve would finish that thread while this conversation stayed open.
 * So each test below asserts both halves -- the right call made, and the
 * wrong one never made.
 */
describe('writing back on a case conversation', () => {
  beforeEach(() => {
    // A case row first, so it is the one that auto-opens.
    mocks.supportThreads.mockResolvedValue(listOf([ANA_CASE_A, ANA]));
  });

  it('sends through the conversation, with no party and no by-address reply', async () => {
    const press = userEvent.setup();
    renderWith();
    await screen.findByText(/about conversation 11/i);
    await senderReady();

    await press.type(replyBox(), 'We have looked at the photo.');
    await press.click(sendButton());

    await waitFor(() => expect(mocks.sendConversationMessage).toHaveBeenCalledWith(11, {
      identity: 'goyo_support', text: 'We have looked at the photo.',
    }));
    // Spelled out as well as implied by the deep equality above: the
    // conversation has already settled whose it is, and a `party` sent here
    // would be a second answer to a question with one.
    const body = mocks.sendConversationMessage.mock.calls[0][1];
    expect(body).not.toHaveProperty('party');
    expect(mocks.supportReply).not.toHaveBeenCalled();
  });

  it('resolves the conversation and never the traveller’s thread', async () => {
    const press = userEvent.setup();
    renderWith();
    await screen.findByText(/about conversation 11/i);

    await press.click(screen.getByRole('button', { name: /^resolve$/i }));

    await waitFor(() => expect(mocks.updateConversation).toHaveBeenCalledWith(
      11, { status: 'Resolved' }));
    expect(mocks.updateSupportThread).not.toHaveBeenCalled();
    // The answer is the whole view, so the pane reads the server's record
    // rather than a copy this page patched: the button flips.
    expect(await screen.findByRole('button', { name: /^reopen$/i })).toBeInTheDocument();
  });

  it('assigns the conversation and never the traveller’s thread', async () => {
    const press = userEvent.setup();
    mocks.feedbackAssignees.mockResolvedValue([
      { email: 'mo@goyo.com', user_name: 'Mo' },
    ]);
    renderWith();
    await screen.findByText(/about conversation 11/i);

    await press.selectOptions(
      screen.getByLabelText(/assign this conversation/i), 'mo@goyo.com');

    await waitFor(() => expect(mocks.updateConversation).toHaveBeenCalledWith(
      11, { assignee_email: 'mo@goyo.com' }));
    expect(mocks.updateSupportThread).not.toHaveBeenCalled();
  });

  /** Mirrors the route's own 400, "Message is empty": neither words nor a
   *  picture is nothing to send, and either one alone is a message. */
  it('cannot send nothing, and can send words or a picture alone', async () => {
    const press = userEvent.setup();
    renderWith();
    await screen.findByText(/about conversation 11/i);
    await senderReady();

    expect(sendButton()).toBeDisabled();

    // Whitespace is not words: the server trims before it decides.
    await press.type(replyBox(), '   ');
    expect(sendButton()).toBeDisabled();

    await press.type(replyBox(), 'Words.');
    expect(sendButton()).toBeEnabled();

    await press.clear(replyBox());
    expect(sendButton()).toBeDisabled();

    await press.upload(attachLabel(), png('shot.png'));
    await waitFor(() => expect(sendButton()).toBeEnabled());
    await press.click(sendButton());

    await waitFor(() => expect(mocks.sendConversationMessage).toHaveBeenCalledWith(11, {
      identity: 'goyo_support', file_tokens: ['tok-shot.png'],
    }));
  });

  /** SUPPORT_FILES_PER_MESSAGE is 3 and the fourth is a 400 the admin has
   *  already paid an upload for, so the control stops offering instead. */
  it('attaches at most three pictures, and says so', async () => {
    const press = userEvent.setup();
    const { toasts } = renderWith();
    await screen.findByText(/about conversation 11/i);
    await senderReady();

    await press.upload(attachLabel(), ['a.png', 'b.png', 'c.png', 'd.png'].map(png));

    await waitFor(() =>
      expect(screen.getByText(/the most a message can carry/i)).toBeInTheDocument());
    expect(mocks.uploadSupportFile).toHaveBeenCalledTimes(3);
    expect(toasts.error).toHaveBeenCalledWith(expect.stringMatching(/at most 3/));
    // And nothing left to pick a fourth with.
    expect(screen.queryByLabelText(/attach a picture/i)).not.toBeInTheDocument();
  });

  /** A Read-only admin may open a case conversation. A composer there would
   *  be a control the route can only answer 403 to. */
  it('offers no composer without case.message', async () => {
    renderWith({ permissions: ['case.view'] });
    await screen.findByText(/about conversation 11/i);

    expect(screen.queryByPlaceholderText(/reply/i)).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^send$/i })).not.toBeInTheDocument();
    expect(screen.getByText(/may read this conversation but not write to it/i))
      .toBeInTheDocument();
  });
});

describe('writing back on a general thread', () => {
  it('still goes through the by-address reply alone', async () => {
    const press = userEvent.setup();
    renderWith();
    await screen.findByText(/my booking is wrong/i);

    await press.type(replyBox(), 'Looking into it');
    await press.click(sendButton());

    await waitFor(() => expect(mocks.supportReply).toHaveBeenCalledWith(
      ANA.email, 'Looking into it'));
    expect(mocks.sendConversationMessage).not.toHaveBeenCalled();
  });

  /**
   * `api.supportReply` posts an address and words, nothing else -- so there
   * is no wire here for a sender name or a picture, whatever the route
   * itself would accept. A disabled picker or a dead paperclip would be a
   * control for something this page cannot do.
   */
  it('offers no attach control and no sender picker', async () => {
    renderWith();
    await screen.findByText(/my booking is wrong/i);

    expect(screen.queryByLabelText(/attach a picture/i)).not.toBeInTheDocument();
    expect(screen.queryByLabelText(/send as/i)).not.toBeInTheDocument();
  });
});

// ── Private notes ───────────────────────────────────────────────────────────

const notesTab = () => screen.getByRole('button', { name: /^notes$/i });
const noteBox = () => screen.getByLabelText(/internal note/i);
const addNoteButton = () => screen.getByRole('button', { name: /add note/i });

describe('internal notes', () => {
  it('posts a case conversation’s note by conversation id', async () => {
    const press = userEvent.setup();
    mocks.supportThreads.mockResolvedValue(listOf([ANA_CASE_A, ANA]));
    renderWith();
    await screen.findByText(/about conversation 11/i);

    await press.click(notesTab());
    await press.type(noteBox(), 'Owner has a prior case.');
    await press.click(addNoteButton());

    await waitFor(() => expect(mocks.addConversationNote).toHaveBeenCalledWith(
      11, 'Owner has a prior case.'));
    expect(mocks.addGeneralNote).not.toHaveBeenCalled();
  });

  it('posts a general thread’s note by address', async () => {
    const press = userEvent.setup();
    renderWith();
    await screen.findByText(/my booking is wrong/i);

    await press.click(notesTab());
    await press.type(noteBox(), 'Refunded by hand.');
    await press.click(addNoteButton());

    await waitFor(() => expect(mocks.addGeneralNote).toHaveBeenCalledWith(
      ANA.email, 'Refunded by hand.'));
    expect(mocks.addConversationNote).not.toHaveBeenCalled();
  });

  /**
   * The server keys a general note by the traveller's ACCOUNT, which an
   * address need not have: a thread outlives the account that wrote it. That
   * 404 is information -- there is nobody to keep a note against -- and it
   * must reach the admin in the server's own words rather than as a failure
   * to retry.
   */
  it('says so when the address has no account left', async () => {
    const press = userEvent.setup();
    mocks.addGeneralNote.mockRejectedValue(Object.assign(
      new Error('Request failed with status code 404'),
      {
        isAxiosError: true,
        response: { status: 404, data: { detail: 'No account with that address' } },
      }));
    const { toasts } = renderWith();
    await screen.findByText(/my booking is wrong/i);

    await press.click(notesTab());
    await press.type(noteBox(), 'Nobody to note this against.');
    await press.click(addNoteButton());

    await waitFor(() => expect(toasts.error).toHaveBeenCalledWith(
      'No account with that address'));
    // What they wrote is still there: a 404 here is not a reason to throw it
    // away, and nothing the admin can retype would fix it.
    expect(noteBox()).toHaveValue('Nobody to note this against.');
  });

  it('is not offered without case.message', async () => {
    renderWith({ permissions: ['case.view'] });
    await screen.findByText(/my booking is wrong/i);

    expect(screen.queryByRole('button', { name: /^notes$/i })).not.toBeInTheDocument();
    expect(screen.queryByLabelText(/internal note/i)).not.toBeInTheDocument();
  });
});

// ── The broadcast notice ────────────────────────────────────────────────────

/**
 * The finding this part of the change fixes.
 *
 * `/api/admin/notices` matches no pattern in any role's rules in
 * `admin_roles.py`, so AccessGuard refuses the POST for a Moderator and a
 * Support Agent; a Read-only admin is allowed GETs alone, so it is refused
 * there too. Only a Super Admin can send one -- and with the recipient blank
 * it reaches every traveller. The sidebar now shows /support to Moderators
 * and Support Agents, correctly, so without this gate they see a broadcast
 * button that can only 403.
 */
describe('the notice composer', () => {
  const noticeButton = () => screen.queryByRole('button', { name: /send notice/i });

  it('is there for a Super Admin', async () => {
    renderWith({ role: 'super_admin' });
    await screen.findByText(/my booking is wrong/i);
    expect(noticeButton()).toBeInTheDocument();
  });

  it('is not there for a Moderator', async () => {
    renderWith({ role: 'moderator' });
    await screen.findByText(/my booking is wrong/i);
    expect(noticeButton()).not.toBeInTheDocument();
  });

  it('is not there for a Support Agent', async () => {
    renderWith({ role: 'support_agent' });
    await screen.findByText(/my booking is wrong/i);
    expect(noticeButton()).not.toBeInTheDocument();
  });

  it('is not there for a Read-only admin', async () => {
    renderWith({ role: 'read_only', permissions: ['case.view'] });
    await screen.findByText(/my booking is wrong/i);
    expect(noticeButton()).not.toBeInTheDocument();
  });

  /**
   * The gate has to be closed while the role is unknown, which is the opposite
   * of what `effectiveRole` alone does: /me has not answered, `role` is null,
   * and `effectiveRole(null)` is 'super_admin' by design, because every admin
   * from before roles is a grandfathered one. So a bare
   * `effectiveRole(role) === 'super_admin'` is OPEN on the first paint for
   * every role, and a Moderator watched a broadcast composer appear and then
   * be taken away. Shown-then-withdrawn is the pattern perms-context.ts rejects
   * for action controls; it chose shown-first for NAVIGATION alone.
   */
  it('is not there before /me has answered', async () => {
    renderWith({ role: null });
    await screen.findByText(/my booking is wrong/i);
    expect(noticeButton()).not.toBeInTheDocument();
  });
});

/**
 * The general thread's own write controls, which predate cases and were
 * ungated until now. Their routes are not: POST /api/admin/support/reply is
 * require_perm("case.message") and PATCH /api/admin/support/{email} is
 * require_perm("case.manage"), so a Read-only admin -- who may open the
 * thread and read it -- was being shown a reply box and a Resolve whose only
 * possible answer was 403. The same fault the notice composer had.
 */
describe('a general thread a Read-only admin opens', () => {
  const readOnly = { role: 'read_only', permissions: ['case.view'] as AdminPermission[] };

  it('offers no reply box, and says why', async () => {
    renderWith(readOnly);
    await screen.findByText(/my booking is wrong/i);

    expect(screen.queryByPlaceholderText('Write a reply…')).not.toBeInTheDocument();
    expect(screen.getByText(/may read this conversation but not write to it/i))
      .toBeInTheDocument();
  });

  it('offers neither Resolve nor the assignee picker', async () => {
    renderWith(readOnly);
    await screen.findByText(/my booking is wrong/i);

    // Exact names, not a pattern: the list's own status filter has a
    // "Resolved" button, and /resolve/i matches that too -- which would
    // have failed this test for the wrong reason.
    expect(screen.queryByRole('button', { name: 'Resolve' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Reopen' })).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Assign this conversation')).not.toBeInTheDocument();
  });

  it('still shows the transcript, which it may read', async () => {
    // The gate is on writing, not on looking: hiding the conversation would
    // be a different and wrong change.
    renderWith(readOnly);
    expect(await screen.findByText(/my booking is wrong/i)).toBeInTheDocument();
  });
});

// ── The case a conversation belongs to ──────────────────────────────────────

/**
 * The misreading this panel exists to prevent.
 *
 * A conversation keeps a status of its own and so does the case behind it,
 * and the two move apart on purpose: resolving the reporter's conversation
 * says nothing about whether the report has been decided. With only the
 * conversation's badge on screen an admin could not see whether the case was
 * still New, who was handling it or how urgent it was -- and the only way to
 * the case itself was to go and find it by hand in the Centre.
 */
describe('the case a conversation belongs to', () => {
  beforeEach(() => {
    // A case row first, so it is the one that auto-opens.
    mocks.supportThreads.mockResolvedValue(listOf([ANA_CASE_A, ANA]));
  });

  const casePanel = () => screen.getByRole('group', {
    name: /the case this conversation belongs to/i,
  });

  it('shows the case’s own status, priority, assignee and spot', async () => {
    mocks.feedbackAssignees.mockResolvedValue([{ email: 'mo@goyo.com', user_name: 'Mo' }]);
    mocks.conversationDetail.mockImplementation((id: number) =>
      Promise.resolve(convDetail(id, `Ana: about conversation ${id}`, {
        status: 'Action Required', priority: 'High',
        assignee_email: 'mo@goyo.com', place_name: 'Blue Lagoon',
      })));
    renderWith();
    await screen.findByText(/about conversation 11/i);

    expect(within(casePanel()).getByText('Action Required')).toBeInTheDocument();
    expect(within(casePanel()).getByText('High')).toBeInTheDocument();
    // The admin's name, as the picker beside the panel has it -- the response
    // carries an address, and no admin surface shows one where a name exists.
    await waitFor(() => expect(within(casePanel()).getByText('Mo')).toBeInTheDocument());
    // What the report is about, which is the one thing here an admin cannot
    // work out from the conversation at all.
    expect(within(casePanel()).getByText('Blue Lagoon')).toBeInTheDocument();
  });

  it('says plainly when nobody is handling the case', async () => {
    renderWith();
    await screen.findByText(/about conversation 11/i);

    // Not a blank line: "nobody has picked this up" is information, and the
    // same unmeasured-as-zero trap as an empty assignee cell.
    expect(within(casePanel()).getByText(/nobody yet/i)).toBeInTheDocument();
  });

  /**
   * The test that matters.
   *
   * `resolvedConv` is the real shape of the divergence: the conversation comes
   * back Resolved and the case behind it is still Under Review. Two bare
   * badges on one screen, one saying Resolved and one saying Under Review,
   * read as a contradiction about one thing instead of the truth about two --
   * so each is attributed out loud to what it describes.
   */
  it('attributes a Resolved conversation and an Under Review case apart', async () => {
    mocks.conversationDetail.mockImplementation((id: number) =>
      Promise.resolve(resolvedConv(id)));
    renderWith();
    await screen.findByText(/about conversation 11/i);

    // The conversation's badge says which thing it is the status of.
    expect(screen.getByText('Conversation: Resolved')).toBeInTheDocument();
    // The case's own status is in the case panel, and the case panel claims
    // nothing about being resolved.
    expect(within(casePanel()).getByText('Under Review')).toBeInTheDocument();
    expect(within(casePanel()).queryByText(/resolved/i)).not.toBeInTheDocument();
    // And the Reopen offered is the conversation's, where the status it flips
    // is: nothing on this page offers to reopen the case.
    expect(screen.getByRole('button', { name: /^reopen$/i })).toBeInTheDocument();
  });

  it('links to the case in the Moderation Centre, by case id', async () => {
    renderWith();
    await screen.findByText(/about conversation 11/i);

    const link = within(casePanel()).getByRole('link', { name: /moderation centre/i });
    // The CASE's id (501), not the conversation's (11) -- /moderation/11
    // would open somebody else's case and look like it had worked.
    expect(link).toHaveAttribute('href', '/moderation/501');
    expect(link.textContent).toContain('GY-000501');
  });

  it('falls back to the case id when the report has no reference', async () => {
    // A report filed before cases had references, named the same way the
    // chips name it rather than through a second fallback.
    mocks.conversationDetail.mockImplementation((id: number) =>
      Promise.resolve(convDetail(id, `Ana: about conversation ${id}`,
        { case_id: 77, case_ref: null })));
    renderWith();
    await screen.findByText(/about conversation 11/i);

    const link = within(casePanel()).getByRole('link', { name: /#77/ });
    expect(link).toHaveAttribute('href', '/moderation/77');
    // Not the list row's reference, which is a different case's.
    expect(within(casePanel()).queryByText(/GY-/)).not.toBeInTheDocument();
  });

  it('says the case is gone, and offers no link to it', async () => {
    mocks.conversationDetail.mockImplementation((id: number) =>
      Promise.resolve(convDetail(id, `Ana: about conversation ${id}`, { gone: true })));
    renderWith();
    await screen.findByText(/about conversation 11/i);

    expect(within(casePanel()).getByText(/has been deleted/i)).toBeInTheDocument();
    // Asserted as an absence on purpose: a link built from a missing id is
    // /moderation/null, a dead end wearing the right label.
    expect(screen.queryByRole('link')).not.toBeInTheDocument();
    expect(document.querySelector('a[href*="/moderation"]')).toBeNull();
  });

  /**
   * Read-only here, and not by omission.
   *
   * Moving a case's status, priority or assignee belongs to the Centre, which
   * has the photo, the timeline and both parties beside the controls. A
   * second set of them on this page would be two screens able to disagree
   * about one case, with an admin looking at whichever they opened first.
   */
  it('offers nothing here that would change the case itself', async () => {
    renderWith();
    await screen.findByText(/about conversation 11/i);
    await senderReady();

    // One link, and no control of any kind.
    expect(within(casePanel()).getAllByRole('link')).toHaveLength(1);
    expect(within(casePanel()).queryAllByRole('combobox')).toHaveLength(0);
    expect(within(casePanel()).queryAllByRole('button')).toHaveLength(0);
    expect(within(casePanel()).queryAllByRole('textbox')).toHaveLength(0);

    // And no second status select anywhere on screen, with every permission
    // granted: the one picker on the conversation assigns the CONVERSATION,
    // and the other two narrow the list.
    expect(screen.getAllByRole('combobox').map(el => el.getAttribute('aria-label')))
      .toEqual(['Filter by kind', 'Filter by assignee', 'Assign this conversation',
        'Send as']);
  });
});

/*
 * What a traveller sent with their message.
 *
 * The server has always put a `files` array on every message of both
 * transcripts -- `_admin_file` fills it from the case_files rows, for the
 * by-address thread (main.py:8745) as well as the conversation. This page
 * rendered `m.text` and nothing else, so an admin saw the words of a message
 * whose whole point was the picture attached to it, with no sign that
 * anything had come with it at all. The Moderation Centre got this right
 * from the start; the inbox an admin actually lives in did not.
 */
describe('a picture sent with a message', () => {
  it('offers the traveller\u2019s attachment on a general thread', async () => {
    mocks.supportThread.mockResolvedValue(
      detail(ANA, 'Ana: here is the screenshot', [travellerFile('ev-1')]));
    renderWith();

    await screen.findByText(/here is the screenshot/i);
    // An offer, not a picture: fetching a traveller's file is an audited act
    // (AuthedImage), so the tile waits to be asked.
    expect(await screen.findByRole('button', { name: /show photo/i })).toBeInTheDocument();
    // And nothing was fetched to draw it.
    expect(mocks.supportFileBlob).not.toHaveBeenCalled();
  });

  it('offers the traveller\u2019s attachment on a case conversation', async () => {
    // A case row first, so it is the one that auto-opens.
    mocks.supportThreads.mockResolvedValue(listOf([ANA_CASE_A, ANA]));
    mocks.conversationDetail.mockImplementation((id: number) => {
      const view = convDetail(id, 'Ana: the photo is still up');
      return Promise.resolve({
        ...view,
        messages: [{ ...view.messages[0], files: [travellerFile('ev-2')] }],
      });
    });
    renderWith();

    await screen.findByText(/the photo is still up/i);
    expect(await screen.findByRole('button', { name: /show photo/i })).toBeInTheDocument();
    expect(mocks.supportFileBlob).not.toHaveBeenCalled();
  });

  /* The sweep takes a solved case's bytes a week later, and the row stays
     behind saying so. A tile offering to show one would be an offer the
     server can only answer 410 to. */
  it('says a swept attachment is gone instead of offering it', async () => {
    mocks.supportThread.mockResolvedValue(
      detail(ANA, 'Ana: here is the screenshot',
             [{ ...travellerFile('ev-3'), deleted: true }]));
    renderWith();

    await screen.findByText(/here is the screenshot/i);
    expect(await screen.findByText(/deleted a week after/i)).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /show photo/i })).toBeNull();
  });


  it('warns on the tiles of a case reported as explicit', async () => {
    mocks.supportThreads.mockResolvedValue(listOf([ANA_CASE_A, ANA]));
    mocks.conversationDetail.mockImplementation((id: number) => {
      const view = convDetail(id, 'Ana: the photo is still up',
                              { sensitive: true });
      return Promise.resolve({
        ...view,
        messages: [{ ...view.messages[0], files: [travellerFile('ev-9')] }],
      });
    });
    renderWith();

    await screen.findByText(/the photo is still up/i);
    // The tile says what it is before it is on screen -- the choice not to
    // look is only the admin's while it is still unfetched.
    expect(await screen.findByRole(
      'button', { name: /reported as explicit/i })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^show photo$/i })).toBeNull();
  });
  /* Our own attachment is gated on nothing beyond case.view and is audited
     nowhere, so holding it back would be a click in the way. */
  it('loads our own attachment without being asked', async () => {
    mocks.supportFileBlob.mockResolvedValue(new Blob(['x']));
    mocks.supportThread.mockResolvedValue(
      detail(ANA, 'Ana: here is the screenshot',
             [{ ...travellerFile('ev-4'), uploader: 'admin' }]));
    renderWith();

    await screen.findByText(/here is the screenshot/i);
    await waitFor(() => expect(mocks.supportFileBlob).toHaveBeenCalledWith('ev-4'));
    expect(screen.queryByRole('button', { name: /show photo/i })).toBeNull();
  });
});
