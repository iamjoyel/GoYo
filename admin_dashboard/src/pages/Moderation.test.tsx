import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import { Moderation } from './Moderation';
import { CASE_STATUSES } from '../api';
import type {
  CaseConversation, CaseDetail, CaseFileMeta, CaseListResponse, CaseMessage, CasePhoto,
  CaseQuery, CaseRecord, CaseRow, CaseStatus, FeedbackAssignee, ReportCategory,
  SupportIdentity,
} from '../api';
import { PermsContext } from '../components/perms-context';
import type { PermsApi } from '../components/perms-context';
import { ToastContext } from '../components/toast-context';
import type { AdminPermission } from '../lib/permissions';

const mocks = vi.hoisted(() => ({
  cases: vi.fn(),
  caseDetail: vi.fn(),
  reportCategories: vi.fn(),
  feedbackAssignees: vi.fn(),
  // The evidence grid's own call, stubbed here so that "it was never made" is
  // something this file can assert rather than something strictApi turns into
  // a rejection that looks like any other failure.
  supportFileBlob: vi.fn(),
  // The conversations' three: the sender names the composer offers, an
  // attachment's upload, and the send itself.
  supportIdentities: vi.fn(),
  uploadSupportFile: vi.fn(),
  sendCaseMessage: vi.fn(),
  navigate: vi.fn(),
  params: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  // strictApi, not a spread of the real api: a call this file forgets to stub
  // has to fail here rather than quietly reach localhost:8000.
  return { ...actual, api: strictApi(actual.api, mocks) };
});

/**
 * Only the two hooks are replaced; `MemoryRouter` is the real one, so the page
 * still renders inside a router exactly as `App.tsx` mounts it. Asserting on
 * the path the page asks for is the whole point of the `useNavigate` seam --
 * a row's button and a link out of one case into another both go through it.
 *
 * `useParams` is mocked rather than driven by a real `Routes` tree because
 * `:id` is an input to this page and the tests need to change it mid-render:
 * the detail column's sequence guard is only testable with two ids one after
 * the other, which is a rerender with a different param and no navigation.
 */
vi.mock('react-router-dom', async importOriginal => {
  const actual = await importOriginal<typeof import('react-router-dom')>();
  return { ...actual, useNavigate: () => mocks.navigate, useParams: () => mocks.params() };
});

/** A full counts record: the server always sends every status, zero included. */
const counts = (over: Partial<Record<CaseStatus, number>> = {}) =>
  Object.fromEntries(CASE_STATUSES.map(s => [s, over[s] ?? 0])) as Record<CaseStatus, number>;

const row = (over: Partial<CaseRow> & { id: number }): CaseRow => {
  const ref = over.case_ref === undefined ? `GY-ABC${over.id}` : over.case_ref;
  return {
    case_ref: ref,
    label: ref ?? `#${over.id}`,
    reason: 'nudity',
    category_label: 'Nudity or sexual content',
    status: 'New',
    solved: false,
    priority: 'Normal',
    assignee_email: null,
    created_at: '2026-12-01T10:00:00',
    updated_at: '2026-12-01T10:00:00',
    place_name: 'Mirissa Beach',
    image_url: '/uploads/visit/1.jpg',
    reporter_id: 11,
    reporter_name: 'nina',
    owner_id: 12,
    owner_name: 'omar',
    evidence: 0,
    unread: 0,
    ...over,
  };
};

const list = (cases: CaseRow[], over: Partial<CaseListResponse> = {}): CaseListResponse => ({
  cases, total: cases.length, page: 1, page_size: 25, counts: counts(), ...over,
});

const category = (key: string, label: string): ReportCategory => ({
  key, label, enabled: true, hides_photo: false, default_priority: 'Normal',
  sort_order: 1, seeded: true, created_at: '2026-01-01T00:00:00', updated_at: null,
});

const CATEGORIES = [
  category('nudity', 'Nudity or sexual content'),
  category('spam_ad', 'Spam or advertising'),
];

const ASSIGNEES: FeedbackAssignee[] = [
  { email: 'dana@goyo.com', user_name: 'dana' },
  { email: 'raj@goyo.com', user_name: 'raj' },
];

const ROWS = [
  row({ id: 7, status: 'Action Required', priority: 'Urgent', evidence: 2, unread: 3 }),
  row({ id: 8, status: 'Under Review', assignee_email: 'dana@goyo.com' }),
];

/** The case the detail column opens. The id is spelled into its reference,
 *  so a case on screen is never confused with one of the list's rows. */
const OPEN_ID = 55;

/**
 * The case record, carrying an `assignee_email` on purpose.
 *
 * That address is an *admin's*, and it is the only address a case response
 * holds: `CaseAction` is an `Omit<ModerationAction, 'subject_email'>` and the
 * reporter and owner panels carry a username and an account id. The privacy
 * test below leans on both halves of that -- the assignee is printed, and
 * every address printed is one of ours.
 */
const record = (over: Partial<CaseRecord> & { id: number }): CaseRecord => {
  const ref = over.case_ref === undefined ? `GY-ABC${over.id}` : over.case_ref;
  return {
    case_ref: ref,
    label: ref ?? `#${over.id}`,
    reason: 'nudity',
    category_label: 'Nudity or sexual content',
    description: 'You can see straight into the changing room.',
    status: 'Action Required',
    status_label: 'Under review',
    solved: false,
    priority: 'Urgent',
    assignee_email: 'dana@goyo.com',
    created_at: '2026-12-01T10:00:00',
    updated_at: '2026-12-02T09:00:00',
    solved_at: null,
    outcome: null,
    place_name: 'Hiriketiya Point',
    sensitive: false,
    duplicate_of: null,
    ...over,
  };
};

const photo = (over: Partial<CasePhoto> = {}): CasePhoto => ({
  id: 501, image_url: '/uploads/visit/55.jpg', moderation_status: 'approved',
  state: 'visible', created_at: '2026-11-30T08:00:00', ...over,
});

const file = (ref: string, over: Partial<CaseFileMeta> = {}): CaseFileMeta => ({
  ref, uploader: 'traveller', content_type: 'image/jpeg', bytes: 2048,
  width: 800, height: 600, created_at: '2026-12-01T10:05:00', deleted: false, ...over,
});

const identity = (
  key: string, display_name: string, over: Partial<SupportIdentity> = {},
): SupportIdentity => ({
  key, display_name, enabled: true, is_default: false, sort_order: 1, seeded: false,
  created_at: '2026-01-01T00:00:00', updated_at: null, ...over,
});

/**
 * Three sender names: the default, another switched on, and a retired one.
 *
 * The retired one is the point of the third. `_usable_identity` answers 400
 * for a sender that is switched off, so offering it would be offering a
 * message that cannot be sent.
 */
const IDENTITIES = [
  identity('goyo_support', 'GoYo Chat Support', { is_default: true, seeded: true }),
  identity('safety_team', 'GoYo Safety Team'),
  identity('retired_desk', 'Retired Desk', { enabled: false }),
];

/** A support message by default: `sender: 'user'` makes it the traveller's. */
const message = (over: Partial<CaseMessage> & { id: number }): CaseMessage => ({
  sender: 'support',
  identity: 'goyo_support',
  sender_name: 'GoYo Chat Support',
  author_email: 'dana@goyo.com',
  kind: 'text',
  text: 'We are looking at this now.',
  created_at: '2026-12-02T09:00:00',
  read: true,
  files: [],
  ...over,
});

const conversation = (over: Partial<CaseConversation> & { id: number }): CaseConversation => ({
  ref: `SUP-${over.id}`, status: 'Open', assignee_email: null,
  created_at: '2026-12-01T10:00:00', resolved_at: null, messages: [], ...over,
});

/** An image to attach, which jsdom is happy to hold as a File. */
const png = (name: string) => new File(['not really a png'], name, { type: 'image/png' });

/** Every figure distinct, so a panel's number cannot be read off the other. */
const detail = (over: Partial<CaseDetail> = {}): CaseDetail => ({
  case: record({ id: OPEN_ID }),
  photo: photo(),
  place: { id: 3, name: 'Hiriketiya Point', status: 'approved' },
  reporter: { id: 11, name: 'nina', status: 'active', reports_made: 9, reports_upheld: 2 },
  owner: { id: 12, name: 'omar', status: 'active', photos: 14, past_cases: 3, actions: [] },
  evidence: [],
  conversations: { reporter: null, owner: null },
  events: [],
  notes: [],
  actions: [],
  duplicates: [],
  related: [],
  ...over,
});

/** A promise this file settles by hand, to land two answers out of order. */
function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((res, rej) => { resolve = res; reject = rej; });
  return { promise, resolve, reject };
}

/**
 * What this page needs to be allowed to do, which the existing tests all get.
 *
 * The page gates the composer on `case.message`, so without a provider every
 * test below would be testing a Read-only admin's view of a case by accident
 * -- the default context grants nothing on purpose. The toast provider is
 * here for the same reason: a send's failure is reported through it, and the
 * default swallows the words the server chose.
 */
const CASEWORK: AdminPermission[] = ['case.view', 'case.message'];

const renderPage = (permissions: AdminPermission[] = CASEWORK) => {
  const toasts = { success: vi.fn(), error: vi.fn() };
  const perms: PermsApi = {
    me: null, permissions, can: perm => permissions.includes(perm), role: null,
  };
  const view = render(
    <PermsContext.Provider value={perms}>
      <ToastContext.Provider value={toasts}>
        <MemoryRouter><Moderation /></MemoryRouter>
      </ToastContext.Provider>
    </PermsContext.Provider>,
  );
  return { ...view, toasts };
};

/** The page at `/moderation/{id}`: the list, with one case open beside it. */
const renderCase = (id: string = String(OPEN_ID), permissions?: AdminPermission[]) => {
  mocks.params.mockReturnValue({ id });
  return renderPage(permissions);
};

/** The detail column alone, so a case's own fields are never read off a row. */
const caseView = () => within(screen.getByRole('region', { name: 'Open case' }));

/**
 * Everything the page prints, with its text nodes kept apart.
 *
 * `document.body.textContent` welds the whole page into one string, which
 * runs the word before an address into the address -- enough to make the
 * privacy check below match "ReviewNormaldana@goyo.com8d" and report an
 * address nobody printed.
 */
const printedText = () => {
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  const parts: string[] = [];
  for (let node = walk.nextNode(); node; node = walk.nextNode()) parts.push(node.textContent ?? '');
  return parts.join(' ');
};

/** The filters the page last asked the server for. */
const lastQuery = () => mocks.cases.mock.calls.at(-1)?.[0] as CaseQuery | undefined;

/** One named control group, so the seg buttons are not confused with the rows. */
const group = (name: string) => within(screen.getByRole('group', { name }));

beforeEach(() => {
  // `restoreMocks` wipes implementations between tests, so they are set here.
  mocks.cases.mockResolvedValue(list(ROWS));
  mocks.caseDetail.mockResolvedValue(detail());
  mocks.reportCategories.mockResolvedValue(CATEGORIES);
  mocks.feedbackAssignees.mockResolvedValue(ASSIGNEES);
  mocks.supportFileBlob.mockResolvedValue(new Blob(['not really a jpeg'], { type: 'image/jpeg' }));
  mocks.supportIdentities.mockResolvedValue(IDENTITIES);
  // A token per file name, so the tokens a message claims can be traced back
  // to the pictures that were attached and in which order.
  mocks.uploadSupportFile.mockImplementation((picked: File) =>
    Promise.resolve({ file_token: `tok-${picked.name}`, width: 90, height: 60, bytes: 16 }));
  mocks.sendCaseMessage.mockResolvedValue({
    message: message({ id: 100, text: 'Sent.' }),
    conversation: { id: 1, ref: 'SUP-1' },
  });
  // No `:id` unless a test asks for one: every list test below renders the
  // page exactly as `/moderation` mounts it.
  mocks.params.mockReturnValue({});
  // jsdom implements neither half of the object-URL pair, and AuthedImage
  // needs both the moment an evidence tile is activated.
  URL.createObjectURL = vi.fn(() => 'blob:goyo/evidence');
  URL.revokeObjectURL = vi.fn();
});

describe('the case list', () => {
  it('renders a row per case, with its evidence and unread counts', async () => {
    renderPage();

    expect(await screen.findByText('GY-ABC7')).toBeInTheDocument();
    expect(screen.getByText('GY-ABC8')).toBeInTheDocument();
    // Two cases plus the header row.
    expect(screen.getAllByRole('row')).toHaveLength(3);

    const first = screen.getByText('GY-ABC7').closest('tr')!;
    expect(within(first).getByText('Mirissa Beach')).toBeInTheDocument();
    expect(within(first).getByText('Nudity or sexual content')).toBeInTheDocument();
    expect(within(first).getByText(/2 files/)).toBeInTheDocument();
    expect(within(first).getByText(/3 unread/)).toBeInTheDocument();

    // A case nobody has taken says so rather than printing an empty cell.
    expect(within(screen.getByText('GY-ABC8').closest('tr')!).getByText('dana@goyo.com'))
      .toBeInTheDocument();
  });

  it('names a case with no reference by its id', async () => {
    mocks.cases.mockResolvedValue(list([row({ id: 42, case_ref: null })]));
    renderPage();

    expect(await screen.findByText('#42')).toBeInTheDocument();
  });

  /**
   * The lossy-label guard. `CASE_STATUS_LABELS` on the server collapses both
   * "Action Required" and "Under Review" into "Under review" for travellers;
   * an admin has to see which of the two a case is actually in.
   */
  it('prints the raw status, not the traveller-facing wording', async () => {
    mocks.cases.mockResolvedValue(list([row({ id: 7, status: 'Action Required' })]));
    renderPage();

    const cells = within((await screen.findByText('GY-ABC7')).closest('tr')!);
    expect(cells.getByText('Action Required')).toBeInTheDocument();
    expect(cells.queryByText('Under review')).not.toBeInTheDocument();
  });

  it('shows the error instead of an empty table when the load fails', async () => {
    mocks.cases.mockRejectedValue(new Error('network down'));
    renderPage();

    expect(await screen.findByText(/could not be loaded/i)).toBeInTheDocument();
    expect(screen.queryByRole('table')).not.toBeInTheDocument();
    expect(screen.queryByText(/No cases match/i)).not.toBeInTheDocument();
  });
});

describe('the filters', () => {
  it('sends a chosen status, "open" for Open, and no status at all for All', async () => {
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('GY-ABC7');
    expect(lastQuery()).not.toHaveProperty('status');

    await press.click(group('Filter by status').getByRole('button', { name: /^Action Required/ }));
    await waitFor(() => expect(lastQuery()?.status).toBe('Action Required'));

    await press.click(group('Filter by status').getByRole('button', { name: /^Open/ }));
    await waitFor(() => expect(lastQuery()?.status).toBe('open'));

    await press.click(group('Filter by status').getByRole('button', { name: /^All/ }));
    await waitFor(() => expect(lastQuery()).not.toHaveProperty('status'));
  });

  it('sends the category key, never its label', async () => {
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('GY-ABC7');
    await waitFor(() =>
      expect(screen.getByRole('option', { name: 'Spam or advertising' })).toBeInTheDocument());

    await press.selectOptions(screen.getByLabelText('Filter by category'), 'spam_ad');

    await waitFor(() => expect(lastQuery()?.category).toBe('spam_ad'));
    expect(lastQuery()?.category).not.toBe('Spam or advertising');
  });

  /**
   * The server ANDs these three, so any two together match nothing and say
   * nothing about why. Asserted on the query rather than on the checkboxes:
   * a toggle that looks off while its filter is still in the URL is the bug.
   */
  it('keeps Unassigned, Mine and a chosen assignee mutually exclusive', async () => {
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('GY-ABC7');

    await press.click(screen.getByRole('button', { name: 'Unassigned' }));
    await waitFor(() => expect(lastQuery()?.unassigned).toBe(true));

    await press.click(screen.getByRole('button', { name: 'Mine' }));
    await waitFor(() => expect(lastQuery()?.mine).toBe(true));
    expect(lastQuery()?.unassigned).toBeUndefined();
    // The acting admin is resolved from the token server-side.
    expect(lastQuery()).not.toHaveProperty('assignee');

    await press.click(screen.getByRole('button', { name: 'Unassigned' }));
    await waitFor(() => expect(lastQuery()?.unassigned).toBe(true));
    expect(lastQuery()?.mine).toBeUndefined();

    await press.selectOptions(screen.getByLabelText('Filter by assignee'), 'raj@goyo.com');
    await waitFor(() => expect(lastQuery()?.assignee).toBe('raj@goyo.com'));
    expect(lastQuery()?.unassigned).toBeUndefined();
    expect(lastQuery()?.mine).toBeUndefined();
  });

  it('sends High priority as a priority filter', async () => {
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('GY-ABC7');

    await press.click(screen.getByRole('button', { name: 'High priority' }));

    await waitFor(() => expect(lastQuery()?.priority).toBe('High'));
  });

  /** A half-typed date is a 400 from the server, so it must not be sent. */
  it('holds a date back until it is a whole date', async () => {
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('GY-ABC7');
    const before = mocks.cases.mock.calls.length;

    await press.type(screen.getByLabelText('Cases from'), '2026-12');
    await waitFor(() => expect(mocks.cases.mock.calls.length).toBeGreaterThanOrEqual(before));
    expect(lastQuery()).not.toHaveProperty('date_from');

    await press.clear(screen.getByLabelText('Cases from'));
    await press.type(screen.getByLabelText('Cases from'), '2026-12-01');
    await waitFor(() => expect(lastQuery()?.date_from).toBe('2026-12-01'));
  });

  it('resets to page 1 when a filter changes', async () => {
    const press = userEvent.setup();
    mocks.cases.mockResolvedValue(list(ROWS, { total: 120 }));
    renderPage();
    await screen.findByText('GY-ABC7');

    await press.click(screen.getByRole('button', { name: 'Next' }));
    await waitFor(() => expect(lastQuery()?.page).toBe(2));

    await press.click(group('Filter by status').getByRole('button', { name: /^Open/ }));
    await waitFor(() => expect(lastQuery()?.status).toBe('open'));
    expect(lastQuery()?.page).toBe(1);
  });
});

/**
 * The race the sequence guard exists for: two loads in flight, the earlier
 * one landing last. Without the guard the page renders the answer to a filter
 * the admin has already moved past.
 */
describe('out-of-order answers', () => {
  it('keeps the newer answer when an older one lands after it', async () => {
    const press = userEvent.setup();
    const older = deferred<CaseListResponse>();
    const newer = deferred<CaseListResponse>();
    mocks.cases
      .mockResolvedValueOnce(list([]))
      .mockReturnValueOnce(older.promise)
      .mockReturnValueOnce(newer.promise);

    renderPage();
    await waitFor(() => expect(mocks.cases).toHaveBeenCalledTimes(1));

    await press.click(group('Filter by status').getByRole('button', { name: /^New/ }));
    await waitFor(() => expect(mocks.cases).toHaveBeenCalledTimes(2));
    await press.click(group('Filter by status').getByRole('button', { name: /^Resolved/ }));
    await waitFor(() => expect(mocks.cases).toHaveBeenCalledTimes(3));

    newer.resolve(list([row({ id: 99, status: 'Resolved' })]));
    expect(await screen.findByText('GY-ABC99')).toBeInTheDocument();

    older.resolve(list([row({ id: 1, status: 'New' })]));
    // Settling a promise is a microtask; a tick is enough for the stale
    // `.then` to have run and overwritten the list, if it were allowed to.
    await Promise.resolve();
    await waitFor(() => expect(screen.getByText('GY-ABC99')).toBeInTheDocument());
    expect(screen.queryByText('GY-ABC1')).not.toBeInTheDocument();
  });

  it('keeps the newer answer when an older one fails after it', async () => {
    const press = userEvent.setup();
    const older = deferred<CaseListResponse>();
    const newer = deferred<CaseListResponse>();
    mocks.cases
      .mockResolvedValueOnce(list([]))
      .mockReturnValueOnce(older.promise)
      .mockReturnValueOnce(newer.promise);

    renderPage();
    await waitFor(() => expect(mocks.cases).toHaveBeenCalledTimes(1));
    await press.click(group('Filter by status').getByRole('button', { name: /^New/ }));
    await waitFor(() => expect(mocks.cases).toHaveBeenCalledTimes(2));
    await press.click(group('Filter by status').getByRole('button', { name: /^Resolved/ }));
    await waitFor(() => expect(mocks.cases).toHaveBeenCalledTimes(3));

    newer.resolve(list([row({ id: 99, status: 'Resolved' })]));
    expect(await screen.findByText('GY-ABC99')).toBeInTheDocument();

    older.reject(new Error('the filter before this one timed out'));
    await Promise.resolve();
    await waitFor(() => expect(screen.getByText('GY-ABC99')).toBeInTheDocument());
    expect(screen.queryByText(/could not be loaded/i)).not.toBeInTheDocument();
  });
});

describe('paging', () => {
  /**
   * A filter that shrinks the match while the admin is on a later page must
   * not leave the panel asking for rows that cannot exist.
   */
  it('asks for a page the match still has', async () => {
    const press = userEvent.setup();
    mocks.cases
      .mockResolvedValueOnce(list(ROWS, { total: 120, page: 1 }))
      .mockResolvedValueOnce(list([], { total: 3, page: 2 }))
      .mockResolvedValueOnce(list(ROWS, { total: 3, page: 1 }));

    renderPage();
    await screen.findByText('GY-ABC7');

    await press.click(screen.getByRole('button', { name: 'Next' }));

    await waitFor(() => expect(mocks.cases).toHaveBeenCalledTimes(3));
    expect(lastQuery()?.page).toBe(1);
  });

  it('counts cases, not rows on the page, in the footer', async () => {
    mocks.cases.mockResolvedValue(list(ROWS, { total: 120 }));
    renderPage();

    expect(await screen.findByText(/of 120 cases/)).toBeInTheDocument();
  });

  /**
   * `counts` is whole-table, so the status buttons must keep their numbers
   * while an admin pages through a filter.
   */
  it('takes the status numbers from the whole-table counts', async () => {
    mocks.cases.mockResolvedValue(list(ROWS, {
      total: 2, counts: counts({ New: 4, 'Action Required': 9, Resolved: 11 }),
    }));
    renderPage();

    const seg = group('Filter by status');
    expect(await screen.findByText('GY-ABC7')).toBeInTheDocument();
    expect(seg.getByRole('button', { name: 'Action Required (9)' })).toBeInTheDocument();
    // "Open" is every unsolved case: 4 + 9, with the 11 resolved left out.
    expect(seg.getByRole('button', { name: 'Open (13)' })).toBeInTheDocument();
    expect(seg.getByRole('button', { name: 'All (24)' })).toBeInTheDocument();
  });
});

describe('opening a case', () => {
  it('gives every row a real button a keyboard can reach', async () => {
    const press = userEvent.setup();
    renderPage();

    const open = await screen.findByRole('button', { name: /^Open case GY-ABC7/ });
    expect(open.tagName).toBe('BUTTON');

    open.focus();
    await press.keyboard('{Enter}');

    expect(mocks.navigate).toHaveBeenCalledWith('/moderation/7');
  });

  it('opens the case a click on the row lands in', async () => {
    const press = userEvent.setup();
    renderPage();

    const row7 = (await screen.findByText('GY-ABC7')).closest('tr')!;
    // A cell that is not the row's button: a convenience, never the only way in.
    await press.click(within(row7).getByText('Nudity or sexual content'));

    expect(mocks.navigate).toHaveBeenCalledWith('/moderation/7');
  });
});

describe('searching', () => {
  it('sends what was typed once, after the pause', async () => {
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('GY-ABC7');

    await press.type(screen.getByPlaceholderText(/GY-/), 'GY-ABC7');

    await waitFor(() => expect(lastQuery()?.q).toBe('GY-ABC7'));
    // One request for the search, not one per keystroke.
    expect(mocks.cases.mock.calls.filter(call => (call[0] as CaseQuery).q === 'GY-ABC7'))
      .toHaveLength(1);
  });
});

/**
 * The overview half of the case detail: what an admin reads before touching
 * anything. The conversations, the notes and timeline and every control that
 * changes a case are later changes and deliberately absent here.
 */
describe('the case detail', () => {
  it('shows the open case beside the list it came from', async () => {
    renderCase();

    expect(await screen.findByRole('region', { name: 'Open case' })).toBeInTheDocument();
    expect(mocks.caseDetail).toHaveBeenCalledWith(OPEN_ID);

    const view = caseView();
    expect(view.getByText('GY-ABC55')).toBeInTheDocument();
    expect(view.getByText('Nudity or sexual content')).toBeInTheDocument();
    expect(view.getByText('Action Required')).toBeInTheDocument();
    expect(view.getByText(/Hiriketiya Point/)).toBeInTheDocument();
    expect(view.getByText(/straight into the changing room/)).toBeInTheDocument();
    // The reporter's record and the owner's: the figures a case is weighed
    // with, and the reason both panels are here at all.
    expect(view.getByText('9')).toBeInTheDocument();
    expect(view.getByText('2')).toBeInTheDocument();
    expect(view.getByText('14')).toBeInTheDocument();
    expect(view.getByText('3')).toBeInTheDocument();
    expect(view.getByText(/nina/)).toBeInTheDocument();
    expect(view.getByText(/omar/)).toBeInTheDocument();

    // And the queue is still there to go back to, unmoved.
    expect(screen.getByRole('table')).toBeInTheDocument();
    expect(screen.getByText('GY-ABC8')).toBeInTheDocument();
  });

  /**
   * The privacy rule, pinned rather than trusted.
   *
   * The type system is the first line of it -- `CaseAction` omits
   * `subject_email` so reaching for a traveller's address is a build error --
   * but a type cannot stop a page printing one it got from somewhere else,
   * and it says nothing about which addresses are allowed. An admin reading a
   * photo report has no business learning either traveller's address; the
   * assignee's is an admin's own and belongs on the case, labelled as such.
   */
  it('prints no traveller address, and the assignee only as the assignee', async () => {
    renderCase();
    await screen.findByRole('region', { name: 'Open case' });

    const printed = printedText();
    const addresses = [...new Set(printed.match(/[\w.+-]+@[\w-]+\.[\w.]+/g) ?? [])];
    // Something IS printed, or the two assertions below would pass on a blank
    // page and prove nothing.
    expect(addresses).toContain('dana@goyo.com');
    expect(addresses.filter(a => !a.endsWith('@goyo.com'))).toEqual([]);
    expect(caseView().getByText('Assigned to dana@goyo.com')).toBeInTheDocument();
    // The travellers are named, and named the only way a case names them.
    expect(printed).not.toContain('nina@traveller.example');
    expect(caseView().getByText(/Account 11/)).toBeInTheDocument();
  });

  /**
   * The most important test of this view.
   *
   * Asking for a traveller's file writes an `evidence_viewed` line onto this
   * case's timeline, deduplicated per admin, per file, per hour. A grid that
   * fetched on render would stamp a line for every file the instant the case
   * was opened, before anybody had looked at anything, and "this admin viewed
   * this evidence" would stop meaning anything at all.
   */
  it('offers evidence without fetching it, and fetches the one activated', async () => {
    const press = userEvent.setup();
    mocks.caseDetail.mockResolvedValue(detail({
      // Reported as explicit, so the tile has to say so while the choice to
      // look is still the admin's -- which is only true before the fetch.
      case: record({ id: OPEN_ID, sensitive: true }),
      evidence: [file('ev-1')],
    }));
    renderCase();

    const offer = await screen.findByRole('button', { name: /Reported as explicit/ });
    expect(mocks.supportFileBlob).not.toHaveBeenCalled();

    await press.click(offer);

    await waitFor(() => expect(mocks.supportFileBlob).toHaveBeenCalledWith('ev-1'));
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);
  });

  /** The row outlives the bytes so the timeline can still say a file was
   *  here. Asking for them is a 410, so there is nothing to offer. */
  it('does not offer to load a file whose bytes are gone', async () => {
    mocks.caseDetail.mockResolvedValue(detail({ evidence: [file('ev-2', { deleted: true })] }));
    renderCase();

    expect(await screen.findByText(/deleted a week after/i)).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /show photo/i })).not.toBeInTheDocument();
    expect(mocks.supportFileBlob).not.toHaveBeenCalled();
  });

  it('says the reported photo is gone rather than rendering a broken image', async () => {
    mocks.caseDetail.mockResolvedValue(detail({ photo: null }));
    renderCase();

    expect(await screen.findByText(/photo has been deleted/i)).toBeInTheDocument();
    expect(caseView().queryByRole('img')).not.toBeInTheDocument();
    expect(caseView().queryByRole('button', { name: /reported photo/i })).not.toBeInTheDocument();
  });

  /**
   * `CasePhoto.state` is `moderation_status` collapsed server-side by a
   * mapping whose default passes an unrecognised value straight through, so
   * the three-member union describes today's column and is not a promise
   * about tomorrow's. The cast is the point of the test: this is a value the
   * real route can send, and a blank badge beside a photo somebody is about
   * to decide on is the worst possible way to say "nobody mapped this".
   */
  it('names a photo state it does not recognise', async () => {
    mocks.caseDetail.mockResolvedValue(detail({
      photo: photo({ state: 'quarantined' as CasePhoto['state'] }),
    }));
    renderCase();

    expect(await screen.findByText(/unknown state/i)).toBeInTheDocument();
    expect(caseView().getByText(/quarantined/)).toBeInTheDocument();
  });

  it('opens the reported photo full size, and closes it on Escape', async () => {
    const press = userEvent.setup();
    renderCase();

    await press.click(await screen.findByRole('button', { name: /Reported photo/i }));

    const dialog = await screen.findByRole('dialog', { name: /Reported photo/i });
    expect(within(dialog).getByRole('img')).toBeInTheDocument();

    await press.keyboard('{Escape}');

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
  });

  /**
   * The detail column's own race, which the list's guard knows nothing about.
   *
   * An admin clicking quickly down a queue leaves two detail requests in
   * flight; if the first answers last, the column fills with the case they
   * have already moved past while the row they clicked sits highlighted.
   */
  it('keeps the newer case when an older detail answer lands after it', async () => {
    const older = deferred<CaseDetail>();
    const newer = deferred<CaseDetail>();
    mocks.caseDetail.mockReturnValueOnce(older.promise).mockReturnValueOnce(newer.promise);

    mocks.params.mockReturnValue({ id: '55' });
    const { rerender } = renderPage();
    await waitFor(() => expect(mocks.caseDetail).toHaveBeenCalledWith(55));

    mocks.params.mockReturnValue({ id: '56' });
    rerender(<MemoryRouter><Moderation /></MemoryRouter>);
    await waitFor(() => expect(mocks.caseDetail).toHaveBeenCalledWith(56));

    newer.resolve(detail({ case: record({ id: 56 }) }));
    expect(await screen.findByText('GY-ABC56')).toBeInTheDocument();

    // Settled inside `act`, so the stale `.then` has run AND React has
    // re-rendered before anything below looks at the DOM. A bare
    // `await Promise.resolve()` then `waitFor` is not enough to catch this:
    // waitFor's first check runs before the pending update reaches the tree,
    // so it passes on the old DOM and the test holds even with the guard
    // taken out -- which is exactly how this was checked.
    await act(async () => { older.resolve(detail({ case: record({ id: 55 }) })); });

    expect(screen.getByText('GY-ABC56')).toBeInTheDocument();
    expect(screen.queryByText('GY-ABC55')).not.toBeInTheDocument();
  });

  it('shows a failed case in its own column, with the list still usable', async () => {
    const press = userEvent.setup();
    mocks.caseDetail.mockRejectedValue(new Error('case 55 timed out'));
    renderCase();

    expect(await screen.findByText('case 55 timed out')).toBeInTheDocument();
    expect(screen.getByRole('table')).toBeInTheDocument();

    await press.click(group('Filter by status').getByRole('button', { name: /^Open/ }));

    await waitFor(() => expect(lastQuery()?.status).toBe('open'));
  });

  /** `/moderation/wat` is an address no case can have, so it is not a request
   *  worth making -- and a NaN sent to the route would answer 422. */
  it('does not ask the server about an address that is not a case number', async () => {
    renderCase('wat');

    expect(await screen.findByText(/not a case number/i)).toBeInTheDocument();
    expect(mocks.caseDetail).not.toHaveBeenCalled();
    expect(screen.getByRole('table')).toBeInTheDocument();
  });
});

/**
 * The two conversations: the reporter's and the photo owner's, each with its
 * own transcript and its own composer.
 *
 * The two are separate on the server so that neither traveller ever sees a
 * word of the other's, which is why the tests below assert the party a
 * message was addressed to and not merely that one was sent. A reply meant
 * for the reporter landing in the owner's conversation would hand one
 * traveller the other's words -- a privacy failure, not a cosmetic bug.
 */
describe('the case conversations', () => {
  const REPORTER_SAID = 'He is in the background of that shot.';
  const OWNER_WAS_TOLD = 'We have held your photo while we look at it.';

  /** Both sides with a message each; pass `null` for an owner nobody has
   *  written to, which is how every case starts. */
  const bothSides = (owner: CaseConversation | null = conversation({
    id: 2, messages: [message({ id: 20, text: OWNER_WAS_TOLD })],
  })) => detail({
    conversations: {
      reporter: conversation({
        id: 1,
        messages: [message({
          id: 10, sender: 'user', identity: null, sender_name: null,
          author_email: null, text: REPORTER_SAID,
        })],
      }),
      owner,
    },
  });

  const tabs = () => group('Conversation');
  const composer = () => screen.getByLabelText(/^Message to the/);
  const sendButton = () => caseView().getByRole('button', { name: 'Send' });
  /** The composer is only usable once the sender names have landed. */
  const ready = () => waitFor(() =>
    expect(screen.getByRole('option', { name: 'GoYo Chat Support' })).toBeInTheDocument());

  it('shows one party at a time, and switches between them', async () => {
    const press = userEvent.setup();
    mocks.caseDetail.mockResolvedValue(bothSides());
    renderCase();
    await screen.findByRole('region', { name: 'Open case' });

    expect(caseView().getByText(REPORTER_SAID)).toBeInTheDocument();
    expect(caseView().queryByText(OWNER_WAS_TOLD)).not.toBeInTheDocument();

    await press.click(tabs().getByRole('button', { name: "Photo's owner" }));

    expect(caseView().getByText(OWNER_WAS_TOLD)).toBeInTheDocument();
    expect(caseView().queryByText(REPORTER_SAID)).not.toBeInTheDocument();
  });

  /**
   * A `kind: 'status'` message is the line the server posts when the case
   * moves on, not something an admin typed. Rendered as a reply bubble it
   * would read as GoYo saying it to the traveller in those words.
   */
  it("renders the server's own status line as a system line, not a reply", async () => {
    const SPOKEN = 'We are looking at the photo now.';
    const AUTOMATIC = 'This case moved to Under Review.';
    mocks.caseDetail.mockResolvedValue(detail({
      conversations: {
        reporter: conversation({
          id: 1,
          messages: [
            message({ id: 10, text: SPOKEN }),
            message({
              id: 11, kind: 'status', identity: null, sender_name: null,
              author_email: null, text: AUTOMATIC,
            }),
          ],
        }),
        owner: null,
      },
    }));
    renderCase();

    const spoken = (await screen.findByText(SPOKEN)).closest('[data-kind]')!;
    const automatic = caseView().getByText(AUTOMATIC).closest('[data-kind]')!;
    expect(spoken).toHaveAttribute('data-kind', 'text');
    expect(automatic).toHaveAttribute('data-kind', 'status');
    // An admin's message is attributed to the name it went out under; the
    // server's line is nobody's words and is attributed to no one.
    expect(within(spoken as HTMLElement).getByText(/GoYo Chat Support/)).toBeInTheDocument();
    expect(within(automatic as HTMLElement).queryByText(/GoYo Chat Support/))
      .not.toBeInTheDocument();
  });

  /**
   * The most important test here, and the same rule the evidence grid above
   * is held to.
   *
   * Asking for a traveller's file writes an `evidence_viewed` line onto this
   * case's timeline, per admin, per file, per hour. A transcript that
   * eagerly loaded ten of their photos would stamp ten lines the instant the
   * case was opened. Our own attachments are audited nowhere and gated on
   * nothing beyond case.view, so holding those back would only be a click in
   * the way.
   */
  it("fetches our own attachment on render and only offers the traveller's", async () => {
    const press = userEvent.setup();
    mocks.caseDetail.mockResolvedValue(detail({
      conversations: {
        reporter: conversation({
          id: 1,
          messages: [
            message({
              id: 10, sender: 'user', identity: null, sender_name: null,
              author_email: null, text: 'Here is a closer look.',
              files: [file('from-them')],
            }),
            message({
              id: 11, text: 'Thank you for that.',
              files: [file('from-us', { uploader: 'admin' })],
            }),
          ],
        }),
        owner: null,
      },
    }));
    renderCase();

    await waitFor(() => expect(mocks.supportFileBlob).toHaveBeenCalledWith('from-us'));
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);
    expect(mocks.supportFileBlob).not.toHaveBeenCalledWith('from-them');

    await press.click(caseView().getByRole('button', { name: /show photo/i }));

    await waitFor(() => expect(mocks.supportFileBlob).toHaveBeenCalledWith('from-them'));
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(2);
  });

  it('sends to the party whose tab is open', async () => {
    const press = userEvent.setup();
    mocks.caseDetail.mockResolvedValue(bothSides());
    renderCase();
    await screen.findByRole('region', { name: 'Open case' });
    await ready();

    await press.type(composer(), 'Thanks for letting us know.');
    await press.click(sendButton());

    await waitFor(() => expect(mocks.sendCaseMessage).toHaveBeenCalledWith(OPEN_ID, {
      party: 'reporter', identity: 'goyo_support', text: 'Thanks for letting us know.',
    }));

    await press.click(tabs().getByRole('button', { name: "Photo's owner" }));
    await press.type(composer(), 'Your photo is held for now.');
    await press.click(sendButton());

    await waitFor(() => expect(mocks.sendCaseMessage).toHaveBeenLastCalledWith(OPEN_ID, {
      party: 'owner', identity: 'goyo_support', text: 'Your photo is held for now.',
    }));
  });

  /** The server answers a message with neither words nor files with 400
   *  "Message is empty", and takes one with either. */
  it('cannot send nothing, and can send words or a picture alone', async () => {
    const press = userEvent.setup();
    mocks.caseDetail.mockResolvedValue(bothSides());
    renderCase();
    await screen.findByRole('region', { name: 'Open case' });
    await ready();

    expect(sendButton()).toBeDisabled();

    // Whitespace is not words: the route trims before it decides.
    await press.type(composer(), '   ');
    expect(sendButton()).toBeDisabled();

    await press.type(composer(), 'Words.');
    expect(sendButton()).toBeEnabled();

    await press.clear(composer());
    expect(sendButton()).toBeDisabled();

    await press.upload(caseView().getByLabelText(/Attach a picture/), png('shot.png'));

    await waitFor(() => expect(sendButton()).toBeEnabled());
    await press.click(sendButton());

    await waitFor(() => expect(mocks.sendCaseMessage).toHaveBeenCalledWith(OPEN_ID, {
      party: 'reporter', identity: 'goyo_support', file_tokens: ['tok-shot.png'],
    }));
  });

  /** SUPPORT_FILES_PER_MESSAGE is 3 and the fourth is a 400, so the control
   *  stops offering rather than uploading a picture that cannot be sent. */
  it('attaches at most three pictures, and says so', async () => {
    const press = userEvent.setup();
    mocks.caseDetail.mockResolvedValue(bothSides());
    const { toasts } = renderCase();
    await screen.findByRole('region', { name: 'Open case' });
    await ready();

    await press.upload(
      caseView().getByLabelText(/Attach a picture/),
      ['a.png', 'b.png', 'c.png', 'd.png'].map(png),
    );

    await waitFor(() =>
      expect(caseView().getByText(/the most a message can carry/i)).toBeInTheDocument());
    expect(mocks.uploadSupportFile).toHaveBeenCalledTimes(3);
    expect(toasts.error).toHaveBeenCalledWith(expect.stringMatching(/at most 3/));
    // And nothing left to pick a fourth with.
    expect(caseView().queryByLabelText(/Attach a picture/)).not.toBeInTheDocument();
  });

  /**
   * The owner's conversation does not exist until an admin writes to them:
   * the key is there and the value is null. An empty transcript would read
   * as a conversation whose messages had gone missing.
   */
  it('says the first message starts the owner conversation, then sends it', async () => {
    const press = userEvent.setup();
    const TOLD = 'We have taken your photo down.';
    mocks.caseDetail.mockResolvedValue(bothSides(null));
    mocks.sendCaseMessage.mockResolvedValue({
      message: message({ id: 30, text: TOLD }),
      conversation: { id: 90, ref: 'SUP-OWNER90' },
    });
    renderCase();
    await screen.findByRole('region', { name: 'Open case' });
    await press.click(tabs().getByRole('button', { name: "Photo's owner" }));

    expect(caseView().getByText(/first message starts one/i)).toBeInTheDocument();
    expect(caseView().queryByText(/could not/i)).not.toBeInTheDocument();

    await ready();
    await press.type(composer(), TOLD);
    await press.click(sendButton());

    await waitFor(() => expect(mocks.sendCaseMessage).toHaveBeenCalledWith(OPEN_ID, {
      party: 'owner', identity: 'goyo_support', text: TOLD,
    }));
    // The reply names the conversation it has just brought into existence,
    // so the transcript fills in without the whole case being fetched again.
    expect(await caseView().findByText(/SUP-OWNER90/)).toBeInTheDocument();
    expect(caseView().getByText(TOLD)).toBeInTheDocument();
    expect(mocks.caseDetail).toHaveBeenCalledTimes(1);
  });

  /** A 409 is information -- the traveller's account is gone -- not a
   *  failure to retry, and it must not cost an admin what they wrote. */
  it("shows a 409 in the server's words and keeps what was typed", async () => {
    const press = userEvent.setup();
    const detailText = "This traveller's account no longer exists";
    mocks.caseDetail.mockResolvedValue(bothSides());
    mocks.sendCaseMessage.mockRejectedValue(Object.assign(
      new Error('Request failed with status code 409'),
      { isAxiosError: true, response: { status: 409, data: { detail: detailText } } }));
    const { toasts } = renderCase();
    await screen.findByRole('region', { name: 'Open case' });
    await ready();

    await press.type(composer(), 'Are you still there?');
    await press.click(sendButton());

    await waitFor(() => expect(toasts.error).toHaveBeenCalledWith(detailText));
    expect(composer()).toHaveValue('Are you still there?');
  });

  it('offers no composer to an admin who may not write to travellers', async () => {
    mocks.caseDetail.mockResolvedValue(bothSides());
    renderCase(String(OPEN_ID), ['case.view']);
    await screen.findByRole('region', { name: 'Open case' });

    // They may read the case, transcript and all...
    expect(caseView().getByText(REPORTER_SAID)).toBeInTheDocument();
    // ...and are not offered a control the route would only answer with 403.
    expect(screen.queryByLabelText(/^Message to the/)).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Send as')).not.toBeInTheDocument();
    expect(caseView().queryByRole('button', { name: 'Send' })).not.toBeInTheDocument();
  });

  /** Two clicks on Send are one message. The second would post the same
   *  words twice into a traveller's conversation. */
  it('does not send twice while one send is in flight', async () => {
    const press = userEvent.setup();
    const inFlight = deferred<{
      message: CaseMessage; conversation: { id: number; ref: string };
    }>();
    mocks.caseDetail.mockResolvedValue(bothSides());
    mocks.sendCaseMessage.mockReturnValue(inFlight.promise);
    renderCase();
    await screen.findByRole('region', { name: 'Open case' });
    await ready();

    await press.type(composer(), 'Noted, thank you.');
    const send = sendButton();
    await press.click(send);

    expect(mocks.sendCaseMessage).toHaveBeenCalledTimes(1);
    expect(send).toBeDisabled();

    await press.click(send);
    expect(mocks.sendCaseMessage).toHaveBeenCalledTimes(1);

    await act(async () => {
      inFlight.resolve({
        message: message({ id: 31, text: 'Noted, thank you.' }),
        conversation: { id: 1, ref: 'SUP-1' },
      });
    });

    expect(mocks.sendCaseMessage).toHaveBeenCalledTimes(1);
    expect(caseView().getByText('Noted, thank you.')).toBeInTheDocument();
  });
});
