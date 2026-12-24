import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, useLocation } from 'react-router-dom';
import { Moderation } from './Moderation';
import { CASE_STATUSES } from '../api';
import type {
  CaseAction, CaseConversation, CaseDetail, CaseEventRow, CaseFileMeta, CaseListResponse, CaseMessage,
  CaseNote, CasePhoto, CaseQuery, CaseRecord, CaseRow, CaseStatus, FeedbackAssignee,
  ReportCategory, SupportIdentity,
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
  // The notes' own call. It is the one case mutation that does not answer
  // with the whole case, which is why the tests below watch what it returns.
  addCaseNote: vi.fn(),
  // The case's own fields, and closing one as a duplicate of another. Both
  // answer with the whole case view, which is what the tests below check the
  // page actually renders rather than patching its own copy.
  updateCase: vi.fn(),
  markCaseDuplicate: vi.fn(),
  // The photo decision. It answers with the whole case view too, which is
  // how a page that kept its own copy of the photo's state is caught.
  casePhotoAction: vi.fn(),
  // The action on the photo owner's account, which answers with the whole
  // case view as well -- the owner's live restrictions come back on it, which
  // is how a page that kept its own copy of them is caught.
  caseAccountAction: vi.fn(),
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

/** An internal note, as the server answers one. */
const note = (over: Partial<CaseNote> & { id: number }): CaseNote => ({
  author_email: 'dana@goyo.com',
  text: 'Spoke to the owner; giving them a day before we hide it.',
  created_at: '2026-12-02T11:00:00',
  ...over,
});

/**
 * One restriction in force on the owner, as a case carries it.
 *
 * A `CaseAction` and not a `ModerationAction`: the address is popped from the
 * response on purpose, and the type is an `Omit` of it so that a panel
 * reaching for one is a build error rather than a blank column.
 */
const liveAction = (over: Partial<CaseAction> & { id: number }): CaseAction => ({
  kind: 'photos_restricted', category: 'photo',
  reason: 'Your photo shows a stranger undressed.',
  internal_note: null, report_ids: [], actor: 'dana@goyo.com',
  created_at: '2026-12-03T09:00:00', expires_at: null, revoked_at: null,
  revoked_by: null, revoke_reason: null, live: true,
  ...over,
});

/** One timeline line. Every member differs by kind, so each is spelled out
 *  by the test that cares and this only fills in the rest. */
const event = (over: Partial<CaseEventRow> & { event: string }): CaseEventRow => ({
  at: '2026-12-02T12:00:00', actor: 'dana@goyo.com',
  from: null, to: null, note: null, detail: null,
  ...over,
});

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

/**
 * The address bar, printed where a test can read it back.
 *
 * The page keeps the status and priority filters in the query string, and
 * `useSearchParams` here is the REAL hook inside the real `MemoryRouter`.
 * `useParams` is mocked because `:id` is an input the tests have to change
 * mid-render; mocking `useSearchParams` the same way would have made
 * `setSearchParams` a no-op, and the filter tests above press the status
 * buttons and assert on the request that follows.
 */
function Address() {
  return <span data-testid="address">{useLocation().search}</span>;
}

/** `search` is the query string the page is entered at, as the bell's own
 *  links arrive: `?status=New`. */
const renderPage = (permissions: AdminPermission[] = CASEWORK, search = '') => {
  const toasts = { success: vi.fn(), error: vi.fn() };
  const perms: PermsApi = {
    me: null, permissions, can: perm => permissions.includes(perm), role: null,
  };
  const view = render(
    <PermsContext.Provider value={perms}>
      <ToastContext.Provider value={toasts}>
        <MemoryRouter initialEntries={[`/moderation${search}`]}>
          <Moderation />
          <Address />
        </MemoryRouter>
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
 * The open case, waited for by something only the LOADED case prints.
 *
 * The `<section>` the queries above reach for is in the tree the moment an
 * `:id` is in the address, while the column is still a spinner, so waiting on
 * the region alone races the fetch -- it passes whenever the answer happens to
 * land in the same flush and fails when a loaded suite makes it land later.
 * `GY-ABC55` is the open case's reference and no row's.
 */
const openCase = async () => {
  await screen.findByText(`GY-ABC${OPEN_ID}`);
  return caseView();
};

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

/** What the page has written to the address, as `?status=New`. */
const address = () => screen.getByTestId('address').textContent;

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
  // The note the server made, carrying back the words it was given: the page
  // appends what it is handed, so a test can tell an appended note from one
  // the box merely left on screen.
  mocks.addCaseNote.mockImplementation((_id: number, text: string) =>
    Promise.resolve(note({ id: 900, text, created_at: '2026-12-03T16:20:00' })));
  // The case as it stands, so a test that only cares what was SENT does not
  // have to describe an answer. The tests that care about the answer return a
  // case that differs from this one.
  mocks.updateCase.mockResolvedValue(detail());
  mocks.markCaseDuplicate.mockResolvedValue(detail());
  mocks.casePhotoAction.mockResolvedValue(detail());
  mocks.caseAccountAction.mockResolvedValue(detail());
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
   * A status the server did not send reads as nought, not as NaN.
   *
   * The route builds `counts` from its own CASE_STATUSES, so today every key
   * is there. But that tuple and the panel's are mirrors of each other, and a
   * mirror drifts: a status added here before the server has it, or dropped
   * there before here, makes one key missing. Summing it unguarded gave
   * `n + undefined` -- NaN, which the segment then printed as "Open (NaN)"
   * beside six perfectly good figures. The cast is the point of the test: the
   * type says the key is always there and the wire does not have to agree.
   */
  it('reads a status the server left out as nought', async () => {
    const partial = counts({ New: 4, 'Action Required': 9 });
    delete (partial as Partial<Record<CaseStatus, number>>)['Under Review'];
    mocks.cases.mockResolvedValue(list(ROWS, { total: 2, counts: partial }));
    renderPage();

    const seg = group('Filter by status');
    expect(await screen.findByText('GY-ABC7')).toBeInTheDocument();
    expect(seg.getByRole('button', { name: 'Open (13)' })).toBeInTheDocument();
    expect(seg.getByRole('button', { name: 'Under Review (0)' })).toBeInTheDocument();
  });

  /**
   * The footer pages by the size the SERVER reports, not by a constant
   * mirrored from it. `load`'s own clampPage already reads `res.page_size`, so
   * a mirror that drifted would have the two controls on one panel disagree
   * about how many pages the queue has -- the label and the Next button
   * computed from the stale figure while the clamp used the real one.
   */
  it('pages by the size the server reported', async () => {
    mocks.cases.mockResolvedValue(list(ROWS, { total: 25, page_size: 10 }));
    renderPage();

    // 1-10, not the 1-25 a mirrored 25 would have printed.
    expect(await screen.findByText(/Showing 1–10 of 25 cases/)).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Next' })).toBeEnabled();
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

/**
 * The internal notes: what admins write to each other about a case.
 *
 * Never to a traveller, which is the whole reason the panel labels the box --
 * the message composer that DOES reach a traveller is on the same screen,
 * and the difference between the two is one wrong click.
 */
describe("the case's internal notes", () => {
  const NOTED = 'Reporter has nine filed and two upheld; weighing it that way.';
  const noteBox = () => screen.getByLabelText('Internal note');
  const addButton = () => caseView().getByRole('button', { name: /Add note/ });
  /** Notes are written in the reply box, in its other mode. */
  const startNote = () => fireEvent.click(caseView().getByRole('button', { name: 'Note' }));

  it('shows each note, who wrote it and when, and says they stay internal', async () => {
    mocks.caseDetail.mockResolvedValue(detail({
      notes: [
        note({ id: 1, text: NOTED }),
        // A stamp of its own, so the author line looked up below is one note's.
        note({ id: 2, text: 'Owner replied.', created_at: '2026-12-02T15:00:00' }),
      ],
    }));
    renderCase();
    await openCase();

    const view = caseView();
    expect(view.getByText(NOTED)).toBeInTheDocument();
    expect(view.getByText('Owner replied.')).toBeInTheDocument();
    // The author and the time are on the same line; the exact stamp is the
    // title, because "2d ago" moves with the clock the suite runs under.
    expect(view.getByTitle('2026-12-02T11:00:00').textContent)
      .toMatch(/dana@goyo\.com/);
    // An admin has to be able to tell this box from the one that reaches a
    // traveller without reading the code.
    expect(view.getAllByText(/only admins see this/i)).toHaveLength(2);
    expect(view.getByText(NOTED).closest('[data-kind]')).toHaveAttribute('data-kind', 'note');
  });

  /**
   * One box writes both, so the draft for one must never go out as the other.
   */
  it('keeps the reply and the note apart in the one box', async () => {
    const press = userEvent.setup();
    renderCase();
    await openCase();

    await press.type(screen.getByLabelText('Message to the reporter'), 'Thank you.');
    startNote();
    expect(noteBox()).toHaveValue('');
    await press.type(noteBox(), 'Ninth report from them.');
    await press.click(addButton());

    await waitFor(() => expect(mocks.addCaseNote)
      .toHaveBeenCalledWith(OPEN_ID, 'Ninth report from them.'));
    expect(mocks.sendCaseMessage).not.toHaveBeenCalled();
    await press.click(caseView().getByRole('button', { name: 'Reply' }));
    expect(screen.getByLabelText('Message to the reporter')).toHaveValue('Thank you.');
  });

  /** The server requires case.message for a note, so a Read-only admin's box
   *  could only ever be answered with a 403. */
  it('offers no note box to an admin who may not write, but shows the notes', async () => {
    mocks.caseDetail.mockResolvedValue(detail({ notes: [note({ id: 1, text: NOTED })] }));
    renderCase(String(OPEN_ID), ['case.view']);
    await openCase();

    expect(caseView().getByText(NOTED)).toBeInTheDocument();
    expect(screen.queryByLabelText('Internal note')).not.toBeInTheDocument();
    expect(caseView().queryByRole('button', { name: /Add note/ })).not.toBeInTheDocument();
  });

  /**
   * `addCaseNote` is the one case mutation that does not answer with the
   * whole case -- it sends `{note}` alone -- so the note it made is appended
   * here. A page that re-fetched the case instead would throw away both
   * composers' drafts and whichever transcript was open.
   */
  it('posts the note, appends what came back, and clears the box', async () => {
    const press = userEvent.setup();
    mocks.caseDetail.mockResolvedValue(detail({ notes: [note({ id: 1, text: NOTED })] }));
    renderCase();
    await openCase();

    startNote();
    await press.type(noteBox(), 'Holding the photo while they answer.');
    await press.click(addButton());

    await waitFor(() => expect(mocks.addCaseNote)
      .toHaveBeenCalledWith(OPEN_ID, 'Holding the photo while they answer.'));
    expect(await caseView().findByText('Holding the photo while they answer.'))
      .toBeInTheDocument();
    // The one that was already there is still there: appended, not replaced.
    expect(caseView().getByText(NOTED)).toBeInTheDocument();
    expect(noteBox()).toHaveValue('');
    // And the case was never asked for again.
    expect(mocks.caseDetail).toHaveBeenCalledTimes(1);
  });

  /** The route answers an empty note with 400 "Note is empty", and it trims
   *  before it decides, so whitespace is not a note. */
  it('cannot add a note of nothing but whitespace', async () => {
    const press = userEvent.setup();
    renderCase();
    await openCase();

    startNote();
    expect(addButton()).toBeDisabled();

    await press.type(noteBox(), '   ');
    expect(addButton()).toBeDisabled();

    await press.type(noteBox(), 'Words.');
    expect(addButton()).toBeEnabled();
    expect(mocks.addCaseNote).not.toHaveBeenCalled();
  });

  /** CASE_NOTE_MAX is 2000 and a longer note is a 400 after it has been
   *  written, so the box stops taking characters instead. */
  it('mirrors the length the server will take', async () => {
    renderCase();
    await openCase();

    startNote();
    expect(noteBox()).toHaveAttribute('maxlength', '2000');
  });

  it('keeps the words in the box when the note cannot be saved', async () => {
    const press = userEvent.setup();
    mocks.addCaseNote.mockRejectedValue(Object.assign(
      new Error('Request failed with status code 500'),
      { isAxiosError: true, response: { status: 500, data: { detail: 'Note not saved' } } }));
    const { toasts } = renderCase();
    await openCase();

    startNote();
    await press.type(noteBox(), 'Worth keeping.');
    await press.click(addButton());

    await waitFor(() => expect(toasts.error).toHaveBeenCalledWith('Note not saved'));
    expect(noteBox()).toHaveValue('Worth keeping.');
  });
});

/**
 * The timeline: how a case got to where it is.
 *
 * `CaseEventRow.event` is a plain string on purpose -- the server can add a
 * kind, and a case older than this panel may already hold one -- so these
 * tests are driven from a list of every kind main.py writes today, and from
 * one it does not, rather than from whatever the renderer happens to know.
 */
describe("the case's timeline", () => {
  /**
   * Every kind of line the server writes, gathered by grepping `_case_event(`
   * and `CaseEvent(` in main.py, with the members each one actually fills.
   *
   * Four of these are not string literals anywhere in main.py:
   * `_case_event(db, report, actor, f"photo_{data.action}", ...)` at
   * main.py:14682 builds the name from the request, so a renderer assembled
   * by grepping for strings misses `photo_keep`, `photo_hide`,
   * `photo_restore` and `photo_remove` -- every decision an admin makes about
   * the photo the case is about. Two more are easy to miss the other way:
   * `duplicate_added` is written onto the OTHER case (main.py:14790) and
   * `evidence_deleted` by the sweep (main.py:12683).
   */
  const EVERY_EVENT: CaseEventRow[] = [
    event({ event: 'created', actor: 'reporter', to: 'New',
            detail: JSON.stringify({ files: 2 }) }),
    event({ event: 'status', from: 'New', to: 'Under Review' }),
    event({ event: 'escalated', from: 'New', to: 'Action Required',
            detail: 'priority Normal → Urgent' }),
    event({ event: 'priority', from: 'Normal', to: 'Urgent' }),
    event({ event: 'assigned', from: 'raj@goyo.com', to: 'dana@goyo.com' }),
    event({ event: 'message', to: 'reporter', detail: 'goyo_support' }),
    event({ event: 'note_added' }),
    event({ event: 'account_action', to: 'suspended', detail: '7 days',
            note: 'Third report upheld.' }),
    event({ event: 'duplicate', to: 'GY-ABC12' }),
    event({ event: 'duplicate_added', to: 'GY-ABC99' }),
    event({ event: 'evidence_viewed', to: 'ev-7' }),
    event({ event: 'evidence_deleted', actor: 'system', detail: '3 files' }),
    event({ event: 'photo_held', actor: 'system', detail: '5 reports' }),
    event({ event: 'appeal_filed', actor: 'owner', to: 'photos_restricted' }),
    event({ event: 'photo_keep', from: 'pending', to: 'approved' }),
    event({ event: 'photo_hide', from: 'approved', to: 'hidden' }),
    event({ event: 'photo_restore', from: 'hidden', to: 'approved' }),
    event({ event: 'photo_remove', from: 'approved', to: 'removed' }),
  ];

  const panel = () => screen.getByRole('region', { name: 'Open case' });
  /** One whole line: the actor, what they did, and when. */
  const line = (kind: string) => panel().querySelector<HTMLElement>(`[data-event="${kind}"]`);
  /**
   * Just the sentence, without the actor or the time.
   *
   * Those two are printed whatever happens, so a check on the whole line
   * would pass on a line whose sentence came out empty -- which is exactly
   * the blank row an unhandled kind produces.
   */
  const said = (kind: string) =>
    panel().querySelector<HTMLElement>(`[data-event="${kind}"] [data-said]`);

  it('says so rather than showing an empty list when nothing has happened', async () => {
    renderCase();
    await openCase();

    expect(caseView().getByText(/nothing has happened on this case yet/i))
      .toBeInTheDocument();
  });

  /**
   * The guard that matters: a kind the server adds without a renderer here
   * has to fail this test rather than reach an admin as a blank row.
   */
  it('renders a readable sentence for every kind of line the server writes', async () => {
    mocks.caseDetail.mockResolvedValue(detail({ events: EVERY_EVENT }));
    renderCase();
    await openCase();

    for (const e of EVERY_EVENT) {
      const sentence = said(e.event);
      expect(sentence, `${e.event} rendered no sentence at all`).not.toBeNull();
      // Two words at least. An actor and a timestamp either side of nothing
      // is the row this test exists to catch.
      expect(sentence?.textContent?.trim(), `${e.event} rendered a blank sentence`)
        .toMatch(/[A-Za-z]{2,}\s+\S+/);
    }
    expect(panel().querySelectorAll('[data-event]')).toHaveLength(EVERY_EVENT.length);
  });

  /**
   * `created` is the one line whose `detail` is not prose: main.py:13750
   * writes `pyjson.dumps({"files": N})`. Printed as it arrives it puts
   * `{"files": 2}` on the first line of every case that came with evidence.
   */
  it('says how many files a report arrived with, and never the raw JSON', async () => {
    mocks.caseDetail.mockResolvedValue(detail({
      events: [event({ event: 'created', actor: 'reporter', to: 'New',
                       detail: JSON.stringify({ files: 2 }) })],
    }));
    renderCase();
    await openCase();

    expect(said('created')?.textContent).toMatch(/2 files/);
    const printed = printedText();
    expect(printed).not.toContain('{"files"');
    expect(printed).not.toContain('{');
  });

  /** A `detail` the parse cannot make sense of must not take the case view
   *  down with it, and must not be printed at an admin either. */
  it('still renders a created line whose detail it cannot parse', async () => {
    mocks.caseDetail.mockResolvedValue(detail({
      events: [
        event({ event: 'created', actor: 'reporter', to: 'New', detail: '{files: 2' }),
      ],
    }));
    renderCase();
    await openCase();

    expect(said('created')?.textContent?.trim()).toMatch(/[A-Za-z]{2,}\s+\S+/);
    expect(printedText()).not.toContain('{files');
  });

  /**
   * `actor` is not always an admin. The server writes "reporter" and "owner"
   * for the travellers' own actions and "system" for the ones nobody took, so
   * calling any of the three an admin would put a colleague's name on
   * something no colleague did.
   */
  it('names the reporter, the owner and the system as what they are', async () => {
    mocks.caseDetail.mockResolvedValue(detail({
      events: [
        event({ event: 'created', actor: 'reporter', to: 'New' }),
        event({ event: 'photo_held', actor: 'system', detail: '5 reports' }),
        event({ event: 'appeal_filed', actor: 'owner', to: 'warning' }),
      ],
    }));
    renderCase();
    await openCase();

    expect(line('created')?.textContent).toMatch(/reporter/i);
    expect(line('created')?.textContent).not.toMatch(/admin/i);
    expect(line('appeal_filed')?.textContent).toMatch(/owner/i);
    expect(line('appeal_filed')?.textContent).not.toMatch(/admin/i);
    // The server's word for "nobody did this" is not a word an admin reads.
    expect(line('photo_held')?.textContent).toMatch(/GoYo/);
    expect(line('photo_held')?.textContent).not.toMatch(/admin/i);
    expect(line('photo_held')?.textContent).not.toMatch(/\bsystem\b/);
  });

  /** The server is free to add a kind, and a case from before this panel may
   *  already hold one. It has to read as a change nobody has worded yet. */
  it('names an event kind it has never seen rather than leaving a blank row', async () => {
    mocks.caseDetail.mockResolvedValue(detail({
      events: [event({ event: 'sentiment_scored', to: 'calm' })],
    }));
    renderCase();
    await openCase();

    const sentence = said('sentiment_scored');
    expect(sentence?.textContent).toContain('sentiment_scored');
    // And what little it knows, rather than the name alone.
    expect(sentence?.textContent).toContain('calm');
  });

  /**
   * The audit line the whole no-eager-fetch rule exists to keep meaningful:
   * who looked at which of a traveller's files, and when.
   */
  it('says who looked at which evidence file, and when', async () => {
    const AT = '2026-12-02T14:30:00';
    mocks.caseDetail.mockResolvedValue(detail({
      events: [event({ event: 'evidence_viewed', actor: 'raj@goyo.com', to: 'ev-7', at: AT })],
    }));
    renderCase();
    await openCase();

    const viewed = line('evidence_viewed')!;
    expect(viewed.textContent).toContain('raj@goyo.com');
    expect(viewed.textContent).toContain('ev-7');
    expect(within(viewed).getByTitle(AT)).toBeInTheDocument();
  });

  /** The internal note an admin recorded against a change is on the line
   *  that change wrote, and is as internal as the notes above. */
  it('shows the note an admin recorded against a change', async () => {
    mocks.caseDetail.mockResolvedValue(detail({
      events: [event({ event: 'status', from: 'New', to: 'Resolved',
                       note: 'Photo was fine after all.' })],
    }));
    renderCase();
    await openCase();

    expect(line('status')?.textContent).toContain('Photo was fine after all.');
  });
});

/**
 * The case's own fields: status, priority, assignee, escalating it, and
 * closing it as a duplicate of another.
 *
 * Two rules shape every test here. The first is that each of these calls
 * answers with the WHOLE case view -- the record, the timeline, both
 * conversations -- because a change writes a line as well as a field, so the
 * answers below deliberately differ from the case that was on screen and from
 * what was asked for. A page that patched its own copy would be stale in two
 * places at once and these tests would catch it.
 *
 * The second is `escalate`. The route refuses it sent with a status or a
 * priority ("Escalating sets the status and priority by itself"), so the
 * escalate test asserts the ABSENCE of both keys rather than the presence of
 * `escalate` -- which is the failure `CasePatch`'s `never` members exist to
 * turn into a build error, and the one a well-meaning edit would reintroduce.
 */
describe("the case's own fields", () => {
  /** Everything the controls need; `CASEWORK` deliberately lacks case.manage. */
  const MANAGE: AdminPermission[] = ['case.view', 'case.message', 'case.manage'];

  const statusPicker = () => screen.getByLabelText('Status');
  const priorityPicker = () => screen.getByLabelText('Priority');
  const assigneePicker = () => screen.getByLabelText('Assignee');
  const changeNote = () => screen.getByLabelText('Note on this change');
  const escalateButton = () => caseView().getByRole('button', { name: /Escalat/ });
  const duplicateBox = () => screen.getByLabelText('Duplicate of case');
  const duplicateButton = () => caseView().getByRole('button', { name: /Mark/ });

  /**
   * The patch the page last sent, as something whose keys can be counted.
   *
   * `toHaveBeenCalledWith` compares like `toEqual`, which treats a key whose
   * value is `undefined` as absent -- so it cannot tell `{escalate: true}`
   * from `{escalate: true, status: undefined}`, and the second of those is a
   * 400. The tests that care read the object and ask whether the key is in it.
   */
  const lastPatch = () =>
    mocks.updateCase.mock.calls.at(-1)?.[1] as Record<string, unknown>;

  /** An axios failure carrying the server's own words, as the page reads it. */
  const refusal = (status: number, said: string) => Object.assign(
    new Error(`Request failed with status code ${status}`),
    { isAxiosError: true, response: { status, data: { detail: said } } });

  it('patches a chosen status and shows the case that came back', async () => {
    const press = userEvent.setup();
    // Neither the status the case held nor the one that was asked for: only a
    // page that takes the ANSWER can show this.
    mocks.updateCase.mockResolvedValue(detail({
      case: record({ id: OPEN_ID, status: 'Resolved' }),
      events: [event({ event: 'status', from: 'Action Required', to: 'Resolved' })],
    }));
    renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    await press.selectOptions(statusPicker(), 'Under Review');

    await waitFor(() => expect(mocks.updateCase)
      .toHaveBeenCalledWith(OPEN_ID, { status: 'Under Review' }));
    await waitFor(() => expect(statusPicker()).toHaveValue('Resolved'));
    // The timeline came back with it, which is the other half a patched copy
    // of the case would have been wrong about.
    expect(caseView().getByText(/moved the case from Action Required to Resolved/))
      .toBeInTheDocument();
  });

  it('patches a chosen priority', async () => {
    const press = userEvent.setup();
    renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    await press.selectOptions(priorityPicker(), 'Low');

    await waitFor(() => expect(mocks.updateCase)
      .toHaveBeenCalledWith(OPEN_ID, { priority: 'Low' }));
  });

  it("patches a chosen assignee's address", async () => {
    const press = userEvent.setup();
    renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    await press.selectOptions(assigneePicker(), 'raj@goyo.com');

    await waitFor(() => expect(mocks.updateCase)
      .toHaveBeenCalledWith(OPEN_ID, { assignee_email: 'raj@goyo.com' }));
  });

  /**
   * Nobody is an explicit `null`, and the three "empty" values mean three
   * different things to the route: the key absent leaves the assignee ALONE
   * (`"assignee_email" in model_fields_set`), so `undefined` -- which axios
   * drops on the way out -- would silently do nothing at all.
   */
  it('clears the assignee with an explicit null, not an empty string', async () => {
    const press = userEvent.setup();
    renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    await press.selectOptions(
      assigneePicker(), within(assigneePicker()).getByRole('option', { name: 'Nobody' }));

    await waitFor(() => expect(mocks.updateCase).toHaveBeenCalled());
    const patch = lastPatch();
    expect(patch).toStrictEqual({ assignee_email: null });
    expect(patch.assignee_email).toBeNull();
    expect(patch.assignee_email).not.toBe('');
  });

  it('sends the note in the box along with the next change', async () => {
    const press = userEvent.setup();
    renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    await press.type(changeNote(), 'Owner answered; giving them a day.');
    await press.selectOptions(statusPicker(), 'Awaiting More Information');

    await waitFor(() => expect(mocks.updateCase).toHaveBeenCalledWith(OPEN_ID, {
      status: 'Awaiting More Information',
      note: 'Owner answered; giving them a day.',
    }));
    // Recorded against the change, so it is not left in the box to ride along
    // with the next one as well.
    await waitFor(() => expect(changeNote()).toHaveValue(''));
  });

  /**
   * The 400 the type exists to prevent, asserted as the absence of the two
   * keys. Anyone "helpfully" sending Urgent and Action Required alongside
   * escalate fails here as well as at the build.
   */
  it('escalates on its own, with no status or priority alongside', async () => {
    const press = userEvent.setup();
    renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    await press.click(escalateButton());

    await waitFor(() => expect(mocks.updateCase).toHaveBeenCalled());
    expect(mocks.updateCase.mock.calls.at(-1)?.[0]).toBe(OPEN_ID);
    expect(lastPatch()).toStrictEqual({ escalate: true });
    expect('status' in lastPatch()).toBe(false);
    expect('priority' in lastPatch()).toBe(false);

    // A note is the one thing that may ride along with it, and still neither
    // of the other two.
    await press.type(changeNote(), 'Second report in a day.');
    await press.click(escalateButton());

    await waitFor(() => expect(mocks.updateCase).toHaveBeenCalledTimes(2));
    expect(lastPatch())
      .toStrictEqual({ escalate: true, note: 'Second report in a day.' });
    expect('status' in lastPatch()).toBe(false);
    expect('priority' in lastPatch()).toBe(false);
  });

  it('marks a duplicate by the reference that was typed, as a string', async () => {
    const press = userEvent.setup();
    mocks.markCaseDuplicate.mockResolvedValue(detail({
      case: record({
        id: OPEN_ID, status: 'Closed',
        duplicate_of: {
          id: 9, label: 'GY-ABC9', case_ref: 'GY-ABC9', status: 'Under Review',
          created_at: '2026-11-28T08:00:00',
        },
      }),
    }));
    renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    // An empty box is the one thing this page refuses by itself.
    expect(duplicateButton()).toBeDisabled();

    await press.type(duplicateBox(), 'GY-ABC9');
    expect(duplicateButton()).toBeEnabled();
    await press.click(duplicateButton());

    await waitFor(() => expect(mocks.markCaseDuplicate)
      .toHaveBeenCalledWith(OPEN_ID, 'GY-ABC9'));
    // A reference, not an id: the server resolves GY-ABC123, "#12" and a bare
    // id, and a number sent here would be a reference the route never sees.
    expect(typeof mocks.markCaseDuplicate.mock.calls.at(-1)?.[1]).toBe('string');
    expect(await caseView().findByText(/This case is a duplicate of/))
      .toBeInTheDocument();
  });

  /** The two refusals are the server's: a reference nobody has, and a case
   *  named as a duplicate of itself. Shown in its words, nothing changed. */
  it("shows the server's refusal and leaves the case as it was", async () => {
    const press = userEvent.setup();
    mocks.markCaseDuplicate.mockRejectedValue(
      refusal(404, 'No case with that reference'));
    const { toasts } = renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    await press.type(duplicateBox(), 'GY-NOPE1');
    await press.click(duplicateButton());

    await waitFor(() => expect(toasts.error)
      .toHaveBeenCalledWith('No case with that reference'));
    expect(statusPicker()).toHaveValue('Action Required');
    expect(caseView().queryByText(/This case is a duplicate of/)).not.toBeInTheDocument();
    // And the reference stays in the box: it is the only copy of what the
    // admin read off the other case.
    expect(duplicateBox()).toHaveValue('GY-NOPE1');
  });

  it('says what the server said when a field cannot be changed', async () => {
    const press = userEvent.setup();
    mocks.updateCase.mockRejectedValue(
      refusal(400, 'Assignee must be an active admin'));
    const { toasts } = renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    await press.selectOptions(assigneePicker(), 'raj@goyo.com');

    await waitFor(() => expect(toasts.error)
      .toHaveBeenCalledWith('Assignee must be an active admin'));
    // Nothing optimistic: the select still shows who has the case.
    expect(assigneePicker()).toHaveValue('dana@goyo.com');
  });

  it('offers no controls to an admin who may not manage a case', async () => {
    renderCase(String(OPEN_ID), ['case.view', 'case.message']);
    await openCase();

    expect(screen.queryByLabelText('Status')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Priority')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Assignee')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Note on this change')).not.toBeInTheDocument();
    expect(caseView().queryByRole('button', { name: /Escalat/ })).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Duplicate of case')).not.toBeInTheDocument();
    expect(caseView().queryByRole('button', { name: /Mark/ })).not.toBeInTheDocument();

    // They still read the case, and are told why there is nothing to press.
    expect(caseView().getByText(/changing room/)).toBeInTheDocument();
    expect(caseView().getByText(/may read this case but not change it/))
      .toBeInTheDocument();
  });

  /** Two clicks are one change. The second would land a second timeline line
   *  for a change that had already been made. */
  it('does not change the case twice while one change is in flight', async () => {
    const press = userEvent.setup();
    const inFlight = deferred<CaseDetail>();
    mocks.updateCase.mockReturnValue(inFlight.promise);
    renderCase(String(OPEN_ID), MANAGE);
    await openCase();

    await press.click(escalateButton());

    expect(mocks.updateCase).toHaveBeenCalledTimes(1);
    expect(escalateButton()).toBeDisabled();
    // Every control, not only the one that was pressed: two answers in flight
    // would each replace the whole case and the later one would win by luck.
    expect(statusPicker()).toBeDisabled();
    expect(priorityPicker()).toBeDisabled();
    expect(assigneePicker()).toBeDisabled();
    expect(duplicateBox()).toBeDisabled();

    await press.click(escalateButton());
    expect(mocks.updateCase).toHaveBeenCalledTimes(1);

    await act(async () => {
      inFlight.resolve(detail({ case: record({ id: OPEN_ID, priority: 'Urgent' }) }));
    });

    expect(mocks.updateCase).toHaveBeenCalledTimes(1);
    expect(escalateButton()).toBeEnabled();
  });
});

/**
 * The photo decision: Keep, Hide, Restore, Remove.
 *
 * Which buttons exist at all is the point of most of these. `restore` is a
 * 409 on anything but a hidden photo -- "Only a hidden photo can be
 * restored", because restore undoes a HIDE, and a photo the safety check or
 * its report count is holding is approved with `keep`, which also closes
 * every report on it. `remove` is behind a second permission the route
 * checks itself, and it is the one action on this page that cannot be undone.
 * A button offered where the server would refuse it is the bug these guard.
 */
describe('the photo decision', () => {
  /** photo.moderate alone: a Moderator who may decide but not delete. */
  const MODERATE: AdminPermission[] = ['case.view', 'case.message', 'photo.moderate'];
  /** Both, which is the only role ever offered Remove. */
  const REMOVE: AdminPermission[] = [...MODERATE, 'photo.remove'];

  /**
   * An axios failure carrying the server's own words, as the page reads it.
   *
   * The same shape the fields block above builds, spelled again rather than
   * lifted out: neither block owns the other's helpers, and the three lines
   * are cheaper than a dependency between two describes.
   */
  const refusal = (status: number, said: string) => Object.assign(
    new Error(`Request failed with status code ${status}`),
    { isAxiosError: true, response: { status, data: { detail: said } } });

  /** A decision button by its exact name: 'Remove' opens the confirmation and
   *  'Remove for good' answers it, and only an exact name tells them apart. */
  const button = (name: string) => caseView().getByRole('button', { name });
  const absent = (name: string) => caseView().queryByRole('button', { name });
  const decisionNote = () => screen.getByLabelText('Note on this decision');
  const ownerBox = () => screen.getByLabelText("What the photo's owner is told");

  /**
   * The body the page last posted, read as an object.
   *
   * `toHaveBeenCalledWith` compares like `toEqual` and cannot tell a key that
   * is absent from one that is `undefined` -- and an `owner_message: undefined`
   * would be a message nobody wrote going to a traveller's conversation if
   * axios ever stopped dropping it.
   */
  const lastBody = () =>
    mocks.casePhotoAction.mock.calls.at(-1)?.[1] as Record<string, unknown>;

  /** The open case with its photo in one particular state. The render is
   *  handed back so a test comparing states can unmount one before the next. */
  const openPhoto = async (over: Partial<CasePhoto>, permissions = REMOVE) => {
    mocks.caseDetail.mockResolvedValue(detail({ photo: photo(over) }));
    const view = renderCase(String(OPEN_ID), permissions);
    await openCase();
    return view;
  };

  it('keeps the photo, with the note and the owner message when they are typed', async () => {
    const press = userEvent.setup();
    await openPhoto({ state: 'visible' });

    await press.click(button('Keep'));

    await waitFor(() => expect(mocks.casePhotoAction).toHaveBeenCalled());
    expect(mocks.casePhotoAction.mock.calls.at(-1)?.[0]).toBe(OPEN_ID);
    // Nothing else: an empty note or an empty message says something the
    // admin did not, and the route acts on every key it is sent.
    expect(lastBody()).toStrictEqual({ action: 'keep' });
    expect('note' in lastBody()).toBe(false);
    expect('owner_message' in lastBody()).toBe(false);

    await press.type(decisionNote(), 'Nothing in it; reporter is on their ninth.');
    await press.type(ownerBox(), 'We looked at your photo and it stays up.');
    await press.click(button('Keep'));

    await waitFor(() => expect(mocks.casePhotoAction).toHaveBeenCalledTimes(2));
    expect(lastBody()).toStrictEqual({
      action: 'keep',
      note: 'Nothing in it; reporter is on their ninth.',
      owner_message: 'We looked at your photo and it stays up.',
    });
    // Recorded against that decision, so neither rides along with the next.
    await waitFor(() => expect(decisionNote()).toHaveValue(''));
    expect(ownerBox()).toHaveValue('');
  });

  /**
   * Deciding the photo usually ends the case. It is a tick on screen because
   * resolving tells the reporter and starts the clock that deletes evidence.
   */
  it.each([
    ['Keep', true, 1], ['Keep', false, 0], ['Hide', true, 0],
  ])('%s with the box ticked %s resolves the case %i times', async (name, ticked, times) => {
    const press = userEvent.setup();
    await openPhoto({ state: 'visible' }, [...REMOVE, 'case.manage']);
    const box = caseView().getByRole('checkbox', { name: /resolves the case/ });
    expect(box).toBeChecked();
    if (!ticked) await press.click(box);
    await press.click(button(name));
    await waitFor(() => expect(mocks.casePhotoAction).toHaveBeenCalledTimes(1));
    await waitFor(() => expect(button(name)).toBeEnabled());
    expect(mocks.updateCase).toHaveBeenCalledTimes(times);
    if (times) expect(mocks.updateCase).toHaveBeenCalledWith(OPEN_ID, { status: 'Resolved' });
  });

  it('settles what was said in either conversation, and only when solving', async () => {
    const press = userEvent.setup();
    const talk = (id: number, message_id: number) => conversation({
      id, messages: [message({ id: message_id, sender: 'user', text: `Said ${message_id}`, read: false })] });
    const solved = (status: 'New' | 'Resolved') => detail({
      case: record({ id: OPEN_ID, status, solved: status === 'Resolved' }),
      conversations: { reporter: talk(1, 41), owner: talk(2, 57) } });
    mocks.caseDetail.mockResolvedValue(solved('New'));
    mocks.updateCase.mockResolvedValue(solved('Resolved'));
    renderCase(String(OPEN_ID), [...REMOVE, 'case.manage']);
    await openCase();
    fireEvent.change(screen.getByLabelText('Priority'), { target: { value: 'High' } });
    await waitFor(() => expect(mocks.updateCase).toHaveBeenLastCalledWith(OPEN_ID, { priority: 'High' }));
    await press.click(await caseView().findByRole('button', { name: 'Mark as read' }));
    expect(mocks.updateCase).toHaveBeenLastCalledWith(OPEN_ID, { status: 'Resolved', read_to: 57 });
    await press.click(button('Reopen'));
    expect(mocks.updateCase).toHaveBeenLastCalledWith(OPEN_ID, { status: 'Under Review' });
  });

  it('keeps the decision on screen when only the resolving fails', async () => {
    const press = userEvent.setup();
    mocks.casePhotoAction.mockResolvedValue(detail({ photo: photo({ state: 'visible' }) }));
    mocks.updateCase.mockRejectedValue(refusal(409, 'Try again'));
    mocks.caseDetail.mockResolvedValue(detail({ photo: photo({ state: 'held' }) }));
    const { toasts } = renderCase(String(OPEN_ID), [...REMOVE, 'case.manage']);
    await openCase();
    await press.click(button('Keep'));
    expect(await caseView().findByText('Visible in the app')).toBeInTheDocument();
    expect(toasts.error).toHaveBeenCalledWith('Try again');
  });

  /**
   * The 409 the Restore button exists to avoid, asserted in all three states.
   *
   * A held photo is the one worth spelling out: it is NOT in the app, so
   * "restore" is the word an admin reaches for -- and it is the one the
   * server refuses. Keep is what approves it, and Keep is offered.
   */
  it('offers Restore only on a hidden photo', async () => {
    const visible = await openPhoto({ state: 'visible', moderation_status: 'approved' });
    expect(absent('Restore')).not.toBeInTheDocument();
    expect(button('Keep')).toBeInTheDocument();
    visible.unmount();

    const held = await openPhoto({ state: 'held', moderation_status: 'pending' });
    expect(absent('Restore')).not.toBeInTheDocument();
    expect(button('Keep')).toBeInTheDocument();
    held.unmount();

    await openPhoto({ state: 'hidden', moderation_status: 'hidden' });
    expect(button('Restore')).toBeInTheDocument();
  });

  /** A button whose only effect is to repeat the state the photo is already
   *  in is a round trip and a timeline line for nothing. */
  it('does not offer Hide on a photo that is already hidden', async () => {
    const visible = await openPhoto({ state: 'visible' });
    expect(button('Hide')).toBeInTheDocument();
    visible.unmount();

    await openPhoto({ state: 'hidden', moderation_status: 'hidden' });
    expect(absent('Hide')).not.toBeInTheDocument();
    expect(button('Restore')).toBeInTheDocument();
  });

  /** The only irreversible thing on the page, so it is asked for twice. */
  it('asks before removing, and posts nothing until the question is answered', async () => {
    const press = userEvent.setup();
    await openPhoto({ state: 'visible' });

    await press.click(button('Remove'));

    const asked = await screen.findByRole('dialog', { name: /Remove this photo for good/i });
    // It says so plainly: this is the one decision nothing can undo.
    expect(within(asked).getByText(/cannot be undone/i)).toBeInTheDocument();
    expect(mocks.casePhotoAction).not.toHaveBeenCalled();

    await press.click(within(asked).getByRole('button', { name: 'Cancel' }));

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    expect(mocks.casePhotoAction).not.toHaveBeenCalled();

    await press.click(button('Remove'));
    const again = await screen.findByRole('dialog', { name: /Remove this photo for good/i });
    await press.click(within(again).getByRole('button', { name: 'Remove for good' }));

    await waitFor(() => expect(mocks.casePhotoAction)
      .toHaveBeenCalledWith(OPEN_ID, { action: 'remove' }));
  });

  /**
   * A Moderator without photo.remove. The route checks `photo.remove` a
   * second time inside itself and answers 403, so the button would be a
   * refusal rather than a decision.
   */
  it('offers no Remove to an admin who may moderate but not delete', async () => {
    await openPhoto({ state: 'visible' }, MODERATE);

    expect(absent('Remove')).not.toBeInTheDocument();
    // The rest of the decision is theirs to make.
    expect(button('Keep')).toBeInTheDocument();
    expect(button('Hide')).toBeInTheDocument();
  });

  /**
   * A Support Agent has neither permission: they work cases and do not decide
   * photos. They still see the photo -- reading the case is their job.
   */
  it('offers no decision at all to an admin who may not moderate photos', async () => {
    await openPhoto({ state: 'visible' }, ['case.view', 'case.message']);

    expect(absent('Keep')).not.toBeInTheDocument();
    expect(absent('Hide')).not.toBeInTheDocument();
    expect(absent('Restore')).not.toBeInTheDocument();
    expect(absent('Remove')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Note on this decision')).not.toBeInTheDocument();
    expect(screen.queryByLabelText("What the photo's owner is told")).not.toBeInTheDocument();

    expect(caseView().getByRole('button', { name: /Reported photo/i })).toBeInTheDocument();
    expect(caseView().getByText(/may look at this photo but not decide/))
      .toBeInTheDocument();
  });

  /** The photo is gone, so every action is the 409 "This photo has already
   *  been removed". Nothing is offered, and it says why. */
  it('offers nothing to decide when the photo is gone', async () => {
    mocks.caseDetail.mockResolvedValue(detail({ photo: null }));
    renderCase(String(OPEN_ID), REMOVE);
    await openCase();

    expect(absent('Keep')).not.toBeInTheDocument();
    expect(absent('Hide')).not.toBeInTheDocument();
    expect(absent('Restore')).not.toBeInTheDocument();
    expect(absent('Remove')).not.toBeInTheDocument();
    expect(caseView().getByText(/nothing left to decide/i)).toBeInTheDocument();
  });

  /**
   * Both 409s, which are information and not bugs: another case got there
   * first, or the owner's account is gone. Said in the server's words, with
   * nothing on screen moved and the message still in the box -- it is the
   * only copy of what the admin wrote.
   */
  it("shows a 409 in the server's words and leaves the case as it was", async () => {
    const press = userEvent.setup();
    mocks.casePhotoAction.mockRejectedValue(
      refusal(409, 'This photo has already been removed'));
    const { toasts } = await openPhoto({ state: 'visible' });

    await press.click(button('Hide'));

    await waitFor(() => expect(toasts.error)
      .toHaveBeenCalledWith('This photo has already been removed'));
    expect(caseView().getByText('Visible in the app')).toBeInTheDocument();
    expect(button('Hide')).toBeEnabled();

    mocks.casePhotoAction.mockRejectedValue(
      refusal(409, "The photo's owner can no longer be reached"));
    await press.type(ownerBox(), 'Your photo is off the wall while we look.');
    await press.click(button('Hide'));

    await waitFor(() => expect(toasts.error)
      .toHaveBeenCalledWith("The photo's owner can no longer be reached"));
    expect(ownerBox()).toHaveValue('Your photo is off the wall while we look.');
    expect(caseView().getByText('Visible in the app')).toBeInTheDocument();
  });

  /**
   * The answer, not the request. The mock returns a photo in a state nobody
   * asked for, which only a page reading the response can show -- and the
   * buttons follow it, so the Restore that was absent a moment ago is there.
   */
  it('shows the photo state that came back, not the one that was asked for', async () => {
    const press = userEvent.setup();
    mocks.casePhotoAction.mockResolvedValue(detail({
      photo: photo({ state: 'hidden', moderation_status: 'hidden' }),
      events: [event({ event: 'photo_hide', from: 'approved', to: 'hidden' })],
    }));
    await openPhoto({ state: 'visible' });

    await press.click(button('Keep'));

    await waitFor(() => expect(caseView().getByText('Hidden')).toBeInTheDocument());
    expect(caseView().queryByText('Visible in the app')).not.toBeInTheDocument();
    expect(button('Restore')).toBeInTheDocument();
    expect(absent('Hide')).not.toBeInTheDocument();
    // The timeline came back with it, which is the other half a patched copy
    // of the case would have been wrong about.
    expect(caseView().getByText(/hid the reported photo/)).toBeInTheDocument();
  });

  /** Two clicks are one decision. The second would be a second timeline line
   *  for a decision already made -- or, on Remove, a 409 on a photo this
   *  admin has just deleted. */
  it('does not decide twice while one decision is in flight', async () => {
    const press = userEvent.setup();
    const inFlight = deferred<CaseDetail>();
    mocks.casePhotoAction.mockReturnValue(inFlight.promise);
    await openPhoto({ state: 'visible' });

    await press.click(button('Hide'));

    expect(mocks.casePhotoAction).toHaveBeenCalledTimes(1);
    // The one that was pressed says what it is doing, so it answers to that
    // name and not to 'Hide' while the decision is out.
    const hiding = button('Hiding…');
    expect(hiding).toBeDisabled();
    // Every other button too, not only that one: two answers in flight would
    // each replace the whole case and the later would win by luck.
    expect(button('Keep')).toBeDisabled();
    expect(button('Remove')).toBeDisabled();
    expect(decisionNote()).toBeDisabled();
    expect(ownerBox()).toBeDisabled();

    await press.click(hiding);
    expect(mocks.casePhotoAction).toHaveBeenCalledTimes(1);

    await act(async () => {
      inFlight.resolve(detail({ photo: photo({ state: 'hidden', moderation_status: 'hidden' }) }));
    });

    expect(mocks.casePhotoAction).toHaveBeenCalledTimes(1);
    expect(button('Keep')).toBeEnabled();
  });
});

/**
 * The action on the photo owner's account: a warning, either restriction, or
 * a suspension.
 *
 * These are the controls on this page that land on a PERSON, and three rules
 * shape every test here.
 *
 * The first is the message. `_issue_moderation_action` refuses a reason
 * shorter than ten characters with a 422, and the reason is not an internal
 * note: the route posts it to the owner in their conversation about this
 * case. So the box is required, the minimum is mirrored here rather than left
 * to the server, and the confirmation says the words are sent.
 *
 * The second is the permissions. The route is behind `account.restrict` and
 * `_issue_moderation_action` checks `account.suspend` separately, so a
 * Moderator who may restrict is offered three of the four and the fourth
 * would be a 403.
 *
 * The third is the answer: like every other change here, this one comes back
 * as the whole case view, with the owner's live restrictions on it. A page
 * that patched its own copy would be one restriction behind on the very panel
 * an admin reads before deciding whether to add another.
 */
describe("the action on the photo owner's account", () => {
  /** account.restrict alone: a Moderator who may restrict but not suspend. */
  const RESTRICT: AdminPermission[] = ['case.view', 'case.message', 'account.restrict'];
  /** Both, which is the only role ever offered Suspend. */
  const SUSPEND: AdminPermission[] = [...RESTRICT, 'account.suspend'];

  /** A real reason, long enough for the route, because a person reads it. */
  const REASON = 'Your photo shows a stranger undressed, so it is off the wall.';

  /** An axios failure carrying the server's own words, as the page reads it. */
  const refusal = (status: number, said: string) => Object.assign(
    new Error(`Request failed with status code ${status}`),
    { isAxiosError: true, response: { status, data: { detail: said } } });

  /** Each by its exact name: 'Suspend' presses the button and 'Suspend the
   *  account' answers its question, and only an exact name tells them apart. */
  const button = (name: string) => caseView().getByRole('button', { name });
  const absent = (name: string) => caseView().queryByRole('button', { name });
  const reasonBox = () => screen.getByLabelText('The reason the owner is shown');
  const actionNote = () => screen.getByLabelText('Note on this action');
  const daysBox = () => screen.getByLabelText('Days it lasts');

  /**
   * The body the page last posted, read as an object.
   *
   * `toHaveBeenCalledWith` compares like `toEqual` and cannot tell a key that
   * is absent from one that is `undefined` -- and `days: undefined` reaching
   * the route would be a duration nobody chose if axios ever stopped dropping
   * it. The tests that care read the object and ask whether the key is in it.
   */
  const lastBody = () =>
    mocks.caseAccountAction.mock.calls.at(-1)?.[1] as Record<string, unknown>;

  const openOwner = async (permissions = SUSPEND, over: Partial<CaseDetail> = {}) => {
    mocks.caseDetail.mockResolvedValue(detail(over));
    const view = renderCase(String(OPEN_ID), permissions);
    await openCase();
    return view;
  };

  /** Press one of them and answer the question it asks. */
  const take = async (
    press: ReturnType<typeof userEvent.setup>, name: string, confirmLabel: string,
  ) => {
    await press.click(button(name));
    const asked = await screen.findByRole('dialog');
    await press.click(within(asked).getByRole('button', { name: confirmLabel }));
  };

  /**
   * All four, because posting the wrong `kind` restricts the wrong thing --
   * and the four differ by one string in a body nobody sees.
   */
  it('posts the kind each button stands for, and the message with it', async () => {
    const press = userEvent.setup();
    await openOwner();

    const each: [string, string, string][] = [
      ['Warn', 'Warn them', 'warning'],
      ['Restrict photos', 'Restrict their photos', 'photos_restricted'],
      ['Restrict Connect', 'Restrict their Connect', 'connect_restricted'],
      ['Suspend', 'Suspend the account', 'suspended'],
    ];
    for (const [name, confirmLabel, kind] of each) {
      await press.type(reasonBox(), REASON);
      await take(press, name, confirmLabel);

      await waitFor(() => expect(lastBody()?.kind).toBe(kind));
      expect(mocks.caseAccountAction.mock.calls.at(-1)?.[0]).toBe(OPEN_ID);
      expect(lastBody().message).toBe(REASON);
      // Nothing else: a note of nothing and a duration nobody chose are both
      // things the admin did not say, and the route acts on every key it is
      // sent.
      expect('note' in lastBody()).toBe(false);
      expect('days' in lastBody()).toBe(false);
      // Cleared by the answer, so no words ride along with the next action.
      await waitFor(() => expect(reasonBox()).toHaveValue(''));
    }
    expect(mocks.caseAccountAction).toHaveBeenCalledTimes(4);
  });

  /**
   * The 422 the box exists to avoid: "Write a reason the person will
   * understand." Mirrored here because the message is the only copy of what
   * the admin wrote, and a refusal after the fact is a paragraph lost.
   */
  it('cannot act on a message the server would refuse, and says why', async () => {
    const press = userEvent.setup();
    await openOwner();

    await press.type(reasonBox(), 'Too short');

    expect(button('Warn')).toBeDisabled();
    expect(button('Suspend')).toBeDisabled();
    expect(caseView().getByText(/at least 10 characters/i)).toBeInTheDocument();

    await press.click(button('Warn'));

    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(mocks.caseAccountAction).not.toHaveBeenCalled();

    await press.type(reasonBox(), ', so it has gone.');
    expect(button('Warn')).toBeEnabled();
  });

  it('sends the note and the days when they are given, and the keys when not', async () => {
    const press = userEvent.setup();
    await openOwner();

    await press.type(reasonBox(), REASON);
    await press.type(actionNote(), 'Third case on this account this month.');
    await take(press, 'Restrict photos', 'Restrict their photos');

    await waitFor(() => expect(mocks.caseAccountAction).toHaveBeenCalledTimes(1));
    expect(lastBody()).toStrictEqual({
      kind: 'photos_restricted', message: REASON,
      note: 'Third case on this account this month.',
    });
    // Until revoked, which is what leaving the box empty means.
    expect('days' in lastBody()).toBe(false);

    await press.type(reasonBox(), REASON);
    await press.type(daysBox(), '7');
    await take(press, 'Restrict Connect', 'Restrict their Connect');

    await waitFor(() => expect(mocks.caseAccountAction).toHaveBeenCalledTimes(2));
    expect(lastBody()).toStrictEqual({
      kind: 'connect_restricted', message: REASON, days: 7,
    });

    // A warning's length is the server's: it lapses after WARNING_DAYS, and a
    // number here would quietly move that date while stopping nothing.
    await press.type(reasonBox(), REASON);
    await press.type(daysBox(), '7');
    await take(press, 'Warn', 'Warn them');

    await waitFor(() => expect(mocks.caseAccountAction).toHaveBeenCalledTimes(3));
    expect(lastBody()).toStrictEqual({ kind: 'warning', message: REASON });
  });

  /**
   * A Moderator with account.restrict and not account.suspend.
   * `_issue_moderation_action` checks the second itself and answers 403, so a
   * Suspend button here would be a refusal rather than a decision.
   */
  it('offers a Moderator the three restrictions and no suspension', async () => {
    await openOwner(RESTRICT);

    expect(button('Warn')).toBeInTheDocument();
    expect(button('Restrict photos')).toBeInTheDocument();
    expect(button('Restrict Connect')).toBeInTheDocument();
    expect(absent('Suspend')).not.toBeInTheDocument();
    // The boxes are theirs: three of the four are still theirs to take.
    expect(reasonBox()).toBeInTheDocument();
  });

  /** A Support Agent works cases and does not restrict anybody. */
  it('offers nothing at all to an admin who may not restrict an account', async () => {
    await openOwner(['case.view', 'case.message']);

    expect(absent('Warn')).not.toBeInTheDocument();
    expect(absent('Restrict photos')).not.toBeInTheDocument();
    expect(absent('Restrict Connect')).not.toBeInTheDocument();
    expect(absent('Suspend')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('The reason the owner is shown')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Note on this action')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Days it lasts')).not.toBeInTheDocument();

    // They still read the case, and are told why there is nothing to press.
    expect(caseView().getByText(/changing room/)).toBeInTheDocument();
    expect(caseView().getByText(/may read this case but not act on/)).toBeInTheDocument();
  });

  /** Every one of them is a question first: these are the actions that land
   *  on a person, and not one of them is a state this group can put back. */
  it('asks before every one of them, and posts nothing until it is answered', async () => {
    const press = userEvent.setup();
    await openOwner();
    await press.type(reasonBox(), REASON);

    for (const name of ['Warn', 'Restrict photos', 'Restrict Connect', 'Suspend']) {
      await press.click(button(name));

      const asked = await screen.findByRole('dialog');
      expect(mocks.caseAccountAction).not.toHaveBeenCalled();

      await press.click(within(asked).getByRole('button', { name: 'Cancel' }));

      await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
      expect(mocks.caseAccountAction).not.toHaveBeenCalled();
    }
    // Nothing was cleared by a question nobody answered.
    expect(reasonBox()).toHaveValue(REASON);
  });

  /**
   * What the question has to say. An admin pressing one of these is about to
   * put something on a person's account and send them words about it, and the
   * one screen that can still stop it has to name all four of those things.
   */
  it('names the kind, the person, how long it lasts and that they are sent the words', async () => {
    const press = userEvent.setup();
    await openOwner();
    await press.type(reasonBox(), REASON);
    await press.type(daysBox(), '7');

    await press.click(button('Suspend'));

    const asked = await screen.findByRole('dialog', { name: /Suspend this account/i });
    expect(within(asked).getByText(/signed out everywhere/i)).toBeInTheDocument();
    // The person as this panel knows them: a username and an account id, and
    // never an address.
    expect(within(asked).getByText(/omar \(account 12\)/)).toBeInTheDocument();
    expect(within(asked).getByText(/lasts 7 days/i)).toBeInTheDocument();
    expect(within(asked).getByText(/sent the words you wrote/i)).toBeInTheDocument();

    await press.click(within(asked).getByRole('button', { name: 'Cancel' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());

    // A warning says its own length, which the server fixes whatever the box
    // on the page holds.
    await press.click(button('Warn'));

    const warned = await screen.findByRole('dialog', { name: /Warn the photo's owner/i });
    expect(within(warned).getByText(/lapses by itself after 30 days/i)).toBeInTheDocument();
    expect(within(warned).getByText(/sent the words you wrote/i)).toBeInTheDocument();
  });

  /** The owner's account is gone, which is the route's own 409. Nothing is
   *  offered, and it says why rather than leaving a gap. */
  it('offers nothing when the photo owner is gone', async () => {
    await openOwner(SUSPEND, { owner: null });

    expect(absent('Warn')).not.toBeInTheDocument();
    expect(absent('Restrict photos')).not.toBeInTheDocument();
    expect(absent('Restrict Connect')).not.toBeInTheDocument();
    expect(absent('Suspend')).not.toBeInTheDocument();
    expect(caseView().getByText(/no account left to act on/i)).toBeInTheDocument();
  });

  /**
   * The 409 "The photo's owner can no longer be found", which is information
   * and not a fault: the account went between the case being opened and the
   * action being taken. Said in the server's words, with nothing on screen
   * moved and the message still in the box -- it is the only copy of it.
   */
  it("shows a 409 in the server's words and leaves the case as it was", async () => {
    const press = userEvent.setup();
    mocks.caseAccountAction.mockRejectedValue(
      refusal(409, "The photo's owner can no longer be found"));
    const { toasts } = await openOwner();

    await press.type(reasonBox(), REASON);
    await take(press, 'Restrict photos', 'Restrict their photos');

    await waitFor(() => expect(toasts.error)
      .toHaveBeenCalledWith("The photo's owner can no longer be found"));
    expect(reasonBox()).toHaveValue(REASON);
    // Nothing optimistic: the owner's panel still says nothing is in force.
    expect(caseView().queryByText('Still in force')).not.toBeInTheDocument();
    expect(button('Restrict photos')).toBeEnabled();
  });

  /**
   * The answer, not the request. The mock comes back with a restriction in
   * force on the owner, which only a page that takes the response can show --
   * and it is the panel an admin reads before adding another.
   */
  it("shows the owner's record that came back, not the one on screen", async () => {
    const press = userEvent.setup();
    mocks.caseAccountAction.mockResolvedValue(detail({
      owner: {
        id: 12, name: 'omar', status: 'active', photos: 14, past_cases: 3,
        actions: [liveAction({ id: 71, kind: 'photos_restricted' })],
      },
      events: [event({ event: 'account_action', to: 'photos_restricted', detail: '7 days' })],
    }));
    await openOwner();

    await press.type(reasonBox(), REASON);
    await take(press, 'Restrict photos', 'Restrict their photos');

    await waitFor(() => expect(caseView().getByText('Still in force')).toBeInTheDocument());
    expect(caseView().getByText(/photos restricted ·/)).toBeInTheDocument();
    // The timeline came back with it, which is the other half a patched copy
    // of the case would have been wrong about.
    expect(caseView().getByText(/acted on the photo owner's account: photos_restricted \(7 days\)/))
      .toBeInTheDocument();
  });

  /** Two clicks are one action. The second would be a second restriction on
   *  the same person for the same case, each with its own message to them. */
  it('does not act twice while one action is in flight', async () => {
    const press = userEvent.setup();
    const inFlight = deferred<CaseDetail>();
    mocks.caseAccountAction.mockReturnValue(inFlight.promise);
    await openOwner();

    await press.type(reasonBox(), REASON);
    await take(press, 'Suspend', 'Suspend the account');

    expect(mocks.caseAccountAction).toHaveBeenCalledTimes(1);
    // The one that was pressed says what it is doing, so it answers to that
    // name and not to 'Suspend' while the action is out.
    const suspending = button('Suspending…');
    expect(suspending).toBeDisabled();
    // Every other control too: two answers in flight would each replace the
    // whole case and the later one would win by luck.
    expect(button('Warn')).toBeDisabled();
    expect(button('Restrict photos')).toBeDisabled();
    expect(reasonBox()).toBeDisabled();
    expect(actionNote()).toBeDisabled();
    expect(daysBox()).toBeDisabled();

    await press.click(suspending);
    expect(mocks.caseAccountAction).toHaveBeenCalledTimes(1);

    await act(async () => {
      inFlight.resolve(detail({
        owner: {
          id: 12, name: 'omar', status: 'suspended', photos: 14, past_cases: 3,
          actions: [liveAction({ id: 72, kind: 'suspended' })],
        },
      }));
    });

    expect(mocks.caseAccountAction).toHaveBeenCalledTimes(1);
    expect(absent('Suspending…')).not.toBeInTheDocument();
    expect(reasonBox()).toBeEnabled();
  });
});

/**
 * The page refreshing itself: the open case every ten seconds, the queue every
 * thirty.
 *
 * Two admins work this panel at once, so a case moves while somebody is
 * reading it -- a colleague takes it, answers the reporter, or decides the
 * photo. The whole of the difficulty is that an admin is also WRITING while
 * that happens, and this panel holds more unsent work than any other: two
 * message drafts, four note boxes, the words a traveller will be sent, a
 * duration and a case reference. A refresh that cost any of them would be
 * worse than being ten seconds stale, which is why half of these tests are
 * about the boxes rather than the requests.
 *
 * Fake timers throughout, so a tick is something a test asks for rather than
 * waits out. `waitFor` is deliberately not used in here: vitest's clock is not
 * the one @testing-library reaches for, and its polling would never fire.
 * `settle` and `tick` do the flushing instead, inside `act`.
 */
describe('the refresh', () => {
  /** Everything already in flight, with React caught up on it. */
  const settle = async () => { await act(async () => {}); };

  /** The clock moved on, with whatever that started caught up on. */
  const tick = async (ms: number) => { await act(async () => { vi.advanceTimersByTime(ms); }); };

  /**
   * Words into a box, and a press, as a stopped clock allows them.
   *
   * `fireEvent` and not user-event in this block: user-event waits out its own
   * delay through `setTimeout` between keystrokes, and with vitest holding the
   * clock those awaits never come back -- every test in here that typed hung
   * for the full thirty seconds and died. One change event is what React sees
   * at the end of a keystroke anyway, and what these tests ask is whether a
   * draft survives a tick, not how the draft got there.
   */
  const typeInto = (box: HTMLElement, value: string) => {
    fireEvent.change(box, { target: { value } });
  };
  const press = (button: HTMLElement) => { fireEvent.click(button); };

  /** A case open on a role that may do everything to it, so every draft box
   *  on the panel is on screen at once. */
  const EVERYTHING: AdminPermission[] = [
    'case.view', 'case.message', 'case.manage', 'photo.moderate', 'account.restrict',
  ];

  const composer = () => screen.getByLabelText(/^Message to the/);
  const escalateButton = () => caseView().getByRole('button', { name: /Escalat/ });

  /** The same case, with one thing changed that is printed nowhere else: the
   *  reporter's own words, which no select and no badge repeats. */
  const changed = (said: string, over: Partial<CaseDetail> = {}) =>
    detail({ case: record({ id: OPEN_ID, description: said }), ...over });

  beforeEach(() => { vi.useFakeTimers(); });
  // Real timers again before the next test, or every file-level helper that
  // waits for anything would be waiting on a clock nobody winds.
  afterEach(() => { vi.useRealTimers(); });

  it('asks for the open case again every ten seconds, and the queue every thirty', async () => {
    renderCase();
    await settle();
    expect(caseView().getByText(/changing room/)).toBeInTheDocument();
    expect(mocks.caseDetail).toHaveBeenCalledTimes(1);
    expect(mocks.cases).toHaveBeenCalledTimes(1);

    await tick(10_000);

    expect(mocks.caseDetail).toHaveBeenCalledTimes(2);
    // The case it is open at, not whatever the list last asked about.
    expect(mocks.caseDetail).toHaveBeenLastCalledWith(OPEN_ID);
    // Ten seconds is the case's figure and not the queue's.
    expect(mocks.cases).toHaveBeenCalledTimes(1);

    await tick(20_000);

    expect(mocks.cases).toHaveBeenCalledTimes(2);
    expect(mocks.caseDetail).toHaveBeenCalledTimes(4);
  });

  it('refreshes the queue with the filter still on it', async () => {
    renderPage(CASEWORK, '?status=New');
    await settle();
    expect(lastQuery()?.status).toBe('New');

    await tick(30_000);

    expect(mocks.cases).toHaveBeenCalledTimes(2);
    // A refresh that dropped the filter would quietly fill the table with
    // every case there is, under filter buttons that say otherwise.
    expect(lastQuery()?.status).toBe('New');
    expect(lastQuery()?.page).toBe(1);
  });

  /** A dashboard left open in a background tab kept the server counting all
   *  day, which is the whole reason `pollWhileVisible` exists. */
  it('asks for nothing while the tab is hidden, and catches up when it comes back', async () => {
    const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false);
    renderCase();
    await settle();
    expect(mocks.caseDetail).toHaveBeenCalledTimes(1);
    expect(mocks.cases).toHaveBeenCalledTimes(1);

    hidden.mockReturnValue(true);
    await act(async () => { document.dispatchEvent(new Event('visibilitychange')); });
    await tick(60_000);

    // Six ticks of the case's clock and two of the queue's, and not one of
    // them asked the server anything.
    expect(mocks.caseDetail).toHaveBeenCalledTimes(1);
    expect(mocks.cases).toHaveBeenCalledTimes(1);

    hidden.mockReturnValue(false);
    await act(async () => { document.dispatchEvent(new Event('visibilitychange')); });

    // Back at once, rather than up to thirty seconds after the admin has
    // returned to a panel they are looking straight at.
    expect(mocks.caseDetail).toHaveBeenCalledTimes(2);
    expect(mocks.cases).toHaveBeenCalledTimes(2);
  });

  /**
   * The central test of the lot.
   *
   * `CaseView` is keyed by `case.id`, and a refresh of the same case cannot
   * change that key -- so a tick that lands replaces the case's data without
   * remounting anything, and the composer keeps its draft. This test is what
   * says so, because the alternative is an assertion in a comment.
   */
  it('leaves a half-written message alone when the case refreshes', async () => {
    const HALF = 'We have looked at your photo and we';
    mocks.caseDetail.mockResolvedValue(detail({
      conversations: { reporter: conversation({ id: 1 }), owner: null },
    }));
    renderCase();
    await settle();

    typeInto(composer(), HALF);
    expect(composer()).toHaveValue(HALF);

    // The case moves under them: a colleague has written to the reporter.
    mocks.caseDetail.mockResolvedValue(changed('A colleague rewrote this.', {
      conversations: {
        reporter: conversation({ id: 1, messages: [message({ id: 61, text: 'Looking now.' })] }),
        owner: null,
      },
    }));
    await tick(10_000);

    // The refresh did land -- both halves of it -- or the assertion below
    // would pass on a page that never refreshed at all.
    expect(mocks.caseDetail).toHaveBeenCalledTimes(2);
    expect(caseView().getByText('A colleague rewrote this.')).toBeInTheDocument();
    expect(caseView().getByText('Looking now.')).toBeInTheDocument();
    // And the words are still where they were typed.
    expect(composer()).toHaveValue(HALF);
  });

  /** Every other box that holds words nobody has sent yet. One test, because
   *  they are one question: does a tick remount anything in the case view. */
  it('leaves every other draft on the panel alone too', async () => {
    const boxes: [string, string][] = [
      ['Internal note', 'Owner answered on the phone.'],
      ['Note on this decision', 'The face is unmistakable.'],
      ["What the photo's owner is told", 'Your photo is off the wall.'],
      ['The reason the owner is shown', 'A stranger is undressed in it.'],
      ['Note on this action', 'Second report on the same photo.'],
      ['Days it lasts', '14'],
      ['Note on this change', 'Escalating after the second report.'],
      ['Duplicate of case', 'GY-ABC12'],
    ];
    renderCase(String(OPEN_ID), EVERYTHING);
    await settle();

    press(caseView().getByRole('button', { name: 'Note' }));
    for (const [name, typed] of boxes) typeInto(screen.getByLabelText(name), typed);

    mocks.caseDetail.mockResolvedValue(changed('A colleague rewrote this.'));
    await tick(10_000);

    expect(mocks.caseDetail).toHaveBeenCalledTimes(2);
    expect(caseView().getByText('A colleague rewrote this.')).toBeInTheDocument();
    for (const [name, typed] of boxes) expect(screen.getByLabelText(name)).toHaveValue(typed);
  });

  /**
   * A refresh that fails changes nothing on screen.
   *
   * This is the one that was actually broken. A failed FETCH has to show its
   * error -- a column left empty behind a faded toast says the case is empty
   * -- but a failed REFRESH has a case on screen already, and putting the load
   * error there instead would state one dropped request as a fact about the
   * case AND unmount `CaseView`, taking every draft above with it.
   */
  it('keeps the case, and the draft, when a refresh fails', async () => {
    const HALF = 'We are still looking at';
    const { toasts } = renderCase();
    await settle();
    typeInto(composer(), HALF);

    mocks.caseDetail.mockRejectedValue(new Error('the case timed out'));
    await tick(10_000);

    expect(mocks.caseDetail).toHaveBeenCalledTimes(2);
    expect(caseView().getByText(/changing room/)).toBeInTheDocument();
    expect(screen.queryByText('the case timed out')).not.toBeInTheDocument();
    expect(composer()).toHaveValue(HALF);
    // And not even a toast: at six a minute for the length of an outage, the
    // news would be the fault rather than the network.
    expect(toasts.error).not.toHaveBeenCalled();
  });

  /** The same for the queue: a refresh that fails is not news every thirty
   *  seconds, though the panel still says so once the first ask fails. */
  it('does not toast a failed refresh of the queue', async () => {
    const { toasts } = renderPage();
    await settle();
    expect(toasts.error).not.toHaveBeenCalled();

    mocks.cases.mockRejectedValue(new Error('network down'));
    await tick(30_000);

    expect(mocks.cases).toHaveBeenCalledTimes(2);
    expect(toasts.error).not.toHaveBeenCalled();
    // Remembered all the same: an empty table would state the failure as a
    // fact about the queue.
    expect(screen.getByText(/could not be loaded/i)).toBeInTheDocument();
  });

  /**
   * A refresh sent before a change must not land on top of its answer.
   *
   * The change answers with the whole case; a tick that went out before it
   * answers with the case as it was. `replaceCase` bumps `detailSeq`, which is
   * what makes the stale answer unusable -- the existing guard, under the new
   * poll.
   */
  it('drops a refresh that answers after a change has been made', async () => {
    const stale = deferred<CaseDetail>();
    renderCase(String(OPEN_ID), EVERYTHING);
    await settle();

    // A refresh goes out and does not answer.
    mocks.caseDetail.mockReturnValueOnce(stale.promise);
    await tick(10_000);
    expect(mocks.caseDetail).toHaveBeenCalledTimes(2);

    // The admin escalates meanwhile, and that answer lands first.
    mocks.updateCase.mockResolvedValue(changed('Escalated by this admin.'));
    press(escalateButton());
    await settle();
    expect(caseView().getByText('Escalated by this admin.')).toBeInTheDocument();

    await act(async () => { stale.resolve(changed('The case before the change.')); });

    expect(caseView().getByText('Escalated by this admin.')).toBeInTheDocument();
    expect(screen.queryByText('The case before the change.')).not.toBeInTheDocument();
  });

  /** And nothing is asked for at all while a change is out: there is nothing
   *  to learn about a case somebody is in the middle of changing. */
  it('does not refresh the case while a change is in flight', async () => {
    const inFlight = deferred<CaseDetail>();
    mocks.updateCase.mockReturnValue(inFlight.promise);
    renderCase(String(OPEN_ID), EVERYTHING);
    await settle();

    press(escalateButton());
    expect(mocks.updateCase).toHaveBeenCalledTimes(1);

    await tick(30_000);

    expect(mocks.caseDetail).toHaveBeenCalledTimes(1);
    // The queue is not the case and holds no answer of the change's, so it
    // keeps refreshing behind it.
    expect(mocks.cases).toHaveBeenCalledTimes(2);

    await act(async () => { inFlight.resolve(changed('Escalated.')); });
    await tick(10_000);

    expect(mocks.caseDetail).toHaveBeenCalledTimes(2);
  });

  /** The list's own guard, which is not the case's, under the same poll. */
  it('drops a refresh of the queue that answers after a newer filter', async () => {
    const stale = deferred<CaseListResponse>();
    renderPage();
    await settle();

    mocks.cases.mockReturnValueOnce(stale.promise);
    await tick(30_000);
    expect(mocks.cases).toHaveBeenCalledTimes(2);

    mocks.cases.mockResolvedValue(list([row({ id: 99, status: 'Resolved' })]));
    press(group('Filter by status').getByRole('button', { name: /^Resolved/ }));
    await settle();
    expect(screen.getByText('GY-ABC99')).toBeInTheDocument();

    await act(async () => { stale.resolve(list([row({ id: 1, status: 'New' })])); });

    expect(screen.getByText('GY-ABC99')).toBeInTheDocument();
    expect(screen.queryByText('GY-ABC1')).not.toBeInTheDocument();
  });

  /**
   * The refresh catching up with what this page already added.
   *
   * A send answers with the message and nothing else, so the transcript holds
   * it beside the stretch the case came with -- and ten seconds later the case
   * comes back carrying it as well. Both halves then hold one message, under
   * one React key: the same sentence twice on screen.
   */
  it('does not print a message twice once the refresh has caught up with it', async () => {
    const SAID = 'We have taken your photo down while we look at it.';
    mocks.caseDetail.mockResolvedValue(detail({
      conversations: { reporter: conversation({ id: 1 }), owner: null },
    }));
    mocks.sendCaseMessage.mockResolvedValue({
      message: message({ id: 77, text: SAID }),
      conversation: { id: 1, ref: 'SUP-1' },
    });
    renderCase();
    await settle();

    typeInto(composer(), SAID);
    press(caseView().getByRole('button', { name: 'Send' }));
    await settle();
    expect(caseView().getAllByText(SAID)).toHaveLength(1);

    mocks.caseDetail.mockResolvedValue(detail({
      conversations: {
        reporter: conversation({ id: 1, messages: [message({ id: 77, text: SAID })] }),
        owner: null,
      },
    }));
    await tick(10_000);

    expect(mocks.caseDetail).toHaveBeenCalledTimes(2);
    expect(caseView().getAllByText(SAID)).toHaveLength(1);
  });

  /** The same for a note, which is the other mutation that answers with one
   *  row rather than the whole case. */
  it('does not print a note twice once the refresh has caught up with it', async () => {
    const NOTED = 'Giving them a day before we hide it.';
    renderCase();
    await settle();

    press(caseView().getByRole('button', { name: 'Note' }));
    typeInto(screen.getByLabelText('Internal note'), NOTED);
    press(caseView().getByRole('button', { name: /Add note/ }));
    await settle();
    expect(caseView().getAllByText(NOTED)).toHaveLength(1);

    // `addCaseNote` is stubbed to answer with id 900, which is the row the
    // case itself now carries.
    mocks.caseDetail.mockResolvedValue(detail({ notes: [note({ id: 900, text: NOTED })] }));
    await tick(10_000);

    expect(mocks.caseDetail).toHaveBeenCalledTimes(2);
    expect(caseView().getAllByText(NOTED)).toHaveLength(1);
  });
});

/**
 * The filter in the address.
 *
 * The notification bell links straight to `/moderation?status=New` and
 * `/moderation?priority=Urgent`, so those two filters are read from the query
 * string rather than kept in this page's own state. Everything else -- the
 * search box, the dates, the category, the assignee, the two assignment
 * toggles -- stays the page's own and is never written to the address.
 */
describe('the filter in the address', () => {
  it('starts on the status the address names', async () => {
    renderPage(CASEWORK, '?status=New');
    await screen.findByText('GY-ABC7');

    expect(lastQuery()?.status).toBe('New');
    // And says so, rather than filtering with every button looking unpressed.
    expect(group('Filter by status').getByRole('button', { name: /^New/ }))
      .toHaveClass('active');
  });

  it('starts on the priority the address names', async () => {
    renderPage(CASEWORK, '?priority=Urgent');
    await screen.findByText('GY-ABC7');

    expect(lastQuery()?.priority).toBe('Urgent');
    // The quick row can only say "High" by itself, so a priority it cannot
    // say gets a pressed button of its own -- or the filter would be in force
    // with nothing on screen saying so.
    expect(group('Quick filters').getByRole('button', { name: 'Urgent priority' }))
      .toHaveAttribute('aria-pressed', 'true');
  });

  /** A status the route does not know is a 400, not an empty list, so a
   *  hand-typed address must not reach the server at all. */
  it('ignores a status or a priority it does not know', async () => {
    renderPage(CASEWORK, '?status=Pending&priority=Critical&nonsense=1');
    await screen.findByText('GY-ABC7');

    expect(lastQuery()).not.toHaveProperty('status');
    expect(lastQuery()).not.toHaveProperty('priority');
    // Ignored silently: the page is the queue, not a complaint about a URL.
    expect(screen.getByRole('table')).toBeInTheDocument();
    expect(group('Filter by status').getByRole('button', { name: /^All/ }))
      .toHaveClass('active');
  });

  it('sends no status and no priority when the address carries none', async () => {
    renderPage();
    await screen.findByText('GY-ABC7');

    expect(lastQuery()).not.toHaveProperty('status');
    expect(lastQuery()).not.toHaveProperty('priority');
  });

  /**
   * The decision, pinned.
   *
   * A status chosen on the page IS written back, so a filtered queue is a link
   * an admin can send a colleague and the bell's own links are addresses the
   * page itself makes. `replace` rather than a push: four clicks down the
   * status row would otherwise be four entries to walk back out through.
   */
  it('writes a status chosen on the page into the address', async () => {
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('GY-ABC7');
    expect(address()).toBe('');

    await press.click(group('Filter by status')
      .getByRole('button', { name: /^Under Review/ }));

    await waitFor(() => expect(lastQuery()?.status).toBe('Under Review'));
    expect(new URLSearchParams(address() ?? '').get('status')).toBe('Under Review');

    await press.click(group('Quick filters').getByRole('button', { name: 'High priority' }));

    await waitFor(() => expect(lastQuery()?.priority).toBe('High'));
    const written = new URLSearchParams(address() ?? '');
    expect(written.get('priority')).toBe('High');
    // The status it was already on is still in there beside it.
    expect(written.get('status')).toBe('Under Review');
  });

  /** Back to All is no status at all, and the address says so rather than
   *  carrying a word the route has never heard of. */
  it('takes the status back out of the address', async () => {
    const press = userEvent.setup();
    renderPage(CASEWORK, '?status=New');
    await screen.findByText('GY-ABC7');

    await press.click(group('Filter by status').getByRole('button', { name: /^All/ }));

    await waitFor(() => expect(lastQuery()).not.toHaveProperty('status'));
    expect(new URLSearchParams(address() ?? '').has('status')).toBe(false);
  });

  /** The other half of the decision: a keystroke is not an address. */
  it('keeps the search box and the dates out of the address', async () => {
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('GY-ABC7');

    await press.type(screen.getByLabelText('Search cases'), 'GY-ABC7');
    await waitFor(() => expect(lastQuery()?.q).toBe('GY-ABC7'));

    await press.type(screen.getByLabelText('Cases from'), '2026-12-01');
    await waitFor(() => expect(lastQuery()?.date_from).toBe('2026-12-01'));

    expect(address()).toBe('');
  });

  /** Opening a case is a navigation, and the filter the queue is under lives
   *  in the address now -- so it has to go with it or the queue behind the
   *  case would reload unfiltered. */
  it('keeps the filter when a case is opened', async () => {
    const press = userEvent.setup();
    renderPage(CASEWORK, '?status=New');
    await screen.findByText('GY-ABC7');

    await press.click(screen.getByRole('button', { name: /^Open case GY-ABC7/ }));

    expect(mocks.navigate).toHaveBeenCalledWith('/moderation/7?status=New');
  });
});
