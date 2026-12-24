import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import { Link, MemoryRouter } from 'react-router-dom';
import userEvent from '@testing-library/user-event';
import { Feedback } from './Feedback';
import type { FeedbackItem, FeedbackQuery, FeedbackResponse } from '../api';

const mocks = vi.hoisted(() => ({
  feedback: vi.fn(),
  feedbackAssignees: vi.fn(),
  feedbackDetail: vi.fn(),
  updateFeedback: vi.fn(),
  bulkFeedback: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  // strictApi, not `{ ...actual.api, ...mocks }`: anything this file forgets
  // to stub must fail here rather than quietly reach the network.
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const item = (id: number): FeedbackItem => ({
  id,
  kind: 'bug',
  text: `Report number ${id}`,
  screen: 'Explore',
  app_version: '1.0.1+48',
  platform: 'android',
  os_version: '14',
  device_model: 'Pixel 8',
  from_account: false,
  created_at: '2026-11-01T09:00:00',
  status: 'New',
  fixed_in: null,
  admin_note: null,
  priority: null,
  severity: null,
  assignee_email: null,
  resolution: null,
  first_response_at: null,
  resolved_at: null,
  updated_at: null,
  install_id: `inst-${id}`,
});

/** One page of a list of `total` items, as the server would report it. */
const page = (query: FeedbackQuery, total: number): FeedbackResponse => {
  const size = query.page_size ?? 50;
  const current = query.page ?? 1;
  const first = (current - 1) * size;
  const count = Math.max(0, Math.min(size, total - first));
  return {
    items: Array.from({ length: count }, (_, i) => item(first + i + 1)),
    counts: { New: total },
    total,
    page: current,
    page_size: size,
    facets: { platform: [], app_version: [], device_model: [], screen: [] },
  };
};

/** The query every call to `api.feedback` was made with, in order. */
let asked: FeedbackQuery[] = [];
let total = 0;
/** When true, the list request is accepted and never answered. */
let hold = false;

const serve = () => {
  mocks.feedback.mockImplementation((query: FeedbackQuery = {}) => {
    asked.push({ ...query });
    if (hold) return new Promise<FeedbackResponse>(() => {});
    return Promise.resolve(page(query, total));
  });
};

beforeEach(() => {
  asked = [];
  hold = false;
  total = 0;
  serve();
  mocks.feedbackAssignees.mockResolvedValue([]);
});

const renderPage = (at = '/feedback') => render(
  <MemoryRouter initialEntries={[at]}>
    <Link to="/feedback?status=New">bell</Link>
    <Feedback />
  </MemoryRouter>,
);

const footer = () => document.querySelector('.pagination')!;

describe('the range label', () => {
  it('states no range at all when there is nothing', async () => {
    total = 0;
    renderPage();
    // "Showing 0–0 of 0" states a range that does not exist.
    expect(await screen.findByText(/no feedback to show/i)).toBeInTheDocument();
  });

  it('does not write a range for a single item', async () => {
    total = 1;
    renderPage();
    expect(await screen.findByText(/^1 item$/)).toBeInTheDocument();
  });

  it('counts from one, not zero', async () => {
    total = 31;
    renderPage();
    await waitFor(() => expect(footer()).toHaveTextContent(/showing 1–31 of 31 items/i));
  });
});

describe('paging', () => {
  it('cannot go back from the first page', async () => {
    total = 60;
    renderPage();
    await screen.findByText('Report number 1');
    expect(screen.getByRole('button', { name: /previous/i })).toBeDisabled();
    expect(screen.getByRole('button', { name: /next/i })).toBeEnabled();
  });

  it('cannot go past the last page', async () => {
    total = 10;
    renderPage();
    await screen.findByText('Report number 1');
    // One page of ten at the default size of fifty.
    expect(screen.getByRole('button', { name: /next/i })).toBeDisabled();
  });

  it('asks the server for the next page', async () => {
    total = 60;
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('Report number 1');

    await press.click(screen.getByRole('button', { name: /next/i }));

    await waitFor(() => expect(asked.at(-1)?.page).toBe(2));
    expect(await screen.findByText('Report number 51')).toBeInTheDocument();
  });

  /**
   * Audit finding B3. The disabled state read the page the server last
   * reported while the click stepped the pending query, so a second Next
   * before the first answer arrived asked for page 3 of 2 — an empty table
   * that then bounced back off the clamp. Both now come from `shown`, which
   * makes the second click idempotent.
   *
   * The list request is held open here precisely so the second click lands
   * in the window where the two numbers disagree; against a fast backend the
   * bug simply does not get a chance to appear.
   */
  it('does not overshoot when Next is clicked twice before the first answer', async () => {
    total = 60;
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('Report number 1');

    hold = true;
    const next = screen.getByRole('button', { name: /next/i });
    await press.click(next);
    await waitFor(() => expect(asked.at(-1)?.page).toBe(2));
    // Still on page 1 as far as the server has told us, so Next is still live.
    expect(screen.getByRole('button', { name: /next/i })).toBeEnabled();

    await press.click(screen.getByRole('button', { name: /next/i }));

    await waitFor(() => expect(asked.length).toBeGreaterThan(2));
    expect(asked.at(-1)?.page).toBe(2);
    expect(asked.map(q => q.page)).not.toContain(3);
  });

  it('changing a filter returns to the first page', async () => {
    // A narrower match makes the page you were on meaningless: page 5 of a
    // filter with two pages is an empty table over a total of sixty.
    total = 60;
    const press = userEvent.setup();
    renderPage();
    await screen.findByText('Report number 1');
    await press.click(screen.getByRole('button', { name: /next/i }));
    await waitFor(() => expect(asked.at(-1)?.page).toBe(2));

    await press.type(screen.getByPlaceholderText(/search/i), 'rotate');

    await waitFor(() => expect(asked.at(-1)?.q).toBe('rotate'));
    expect(asked.at(-1)?.page).toBe(1);
  });
});

describe('arriving from the bell', () => {
  const lastStatus = () => mocks.feedback.mock.lastCall?.[0]?.status;

  it('opens on the status the link asked for', async () => {
    renderPage('/feedback?status=New');
    await waitFor(() => expect(lastStatus()).toBe('New'));
  });

  it('applies it even when the page is already open', async () => {
    const press = userEvent.setup();
    renderPage();
    await waitFor(() => expect(lastStatus()).toBe(''));
    await press.click(screen.getByText('bell'));
    await waitFor(() => expect(lastStatus()).toBe('New'));
  });

  it('ignores a status the server does not know', async () => {
    renderPage('/feedback?status=Nonsense');
    await waitFor(() => expect(lastStatus()).toBe(''));
  });
});
