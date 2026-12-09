import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import { Moderation } from './Moderation';
import { CASE_STATUSES } from '../api';
import type {
  CaseListResponse, CaseQuery, CaseRow, CaseStatus, FeedbackAssignee, ReportCategory,
} from '../api';

const mocks = vi.hoisted(() => ({
  cases: vi.fn(),
  reportCategories: vi.fn(),
  feedbackAssignees: vi.fn(),
  navigate: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  // strictApi, not a spread of the real api: a call this file forgets to stub
  // has to fail here rather than quietly reach localhost:8000.
  return { ...actual, api: strictApi(actual.api, mocks) };
});

/**
 * Only `useNavigate` is replaced; `MemoryRouter` is the real one, so the page
 * still renders inside a router exactly as `App.tsx` mounts it. Asserting on
 * the path the page asks for is the whole point of this seam: the case detail
 * does not exist yet, so there is nothing at `/moderation/7` to look for.
 */
vi.mock('react-router-dom', async importOriginal => {
  const actual = await importOriginal<typeof import('react-router-dom')>();
  return { ...actual, useNavigate: () => mocks.navigate };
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

/** A promise this file settles by hand, to land two answers out of order. */
function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((res, rej) => { resolve = res; reject = rej; });
  return { promise, resolve, reject };
}

const renderPage = () => render(<MemoryRouter><Moderation /></MemoryRouter>);

/** The filters the page last asked the server for. */
const lastQuery = () => mocks.cases.mock.calls.at(-1)?.[0] as CaseQuery | undefined;

/** One named control group, so the seg buttons are not confused with the rows. */
const group = (name: string) => within(screen.getByRole('group', { name }));

beforeEach(() => {
  // `restoreMocks` wipes implementations between tests, so they are set here.
  mocks.cases.mockResolvedValue(list(ROWS));
  mocks.reportCategories.mockResolvedValue(CATEGORIES);
  mocks.feedbackAssignees.mockResolvedValue(ASSIGNEES);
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
