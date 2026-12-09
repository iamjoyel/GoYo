import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import { PhotoReview } from './PhotoReview';
import { reasonFor } from '../lib/photoReview';
import { ToastProvider } from '../components/Toast';
import type { PhotoReviewItem } from '../api';

const mocks = vi.hoisted(() => ({
  getPhotoReview: vi.fn(),
  approveReviewedPhoto: vi.fn(),
  rejectReviewedPhoto: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const item = (id: number, over: Partial<PhotoReviewItem> = {}): PhotoReviewItem => ({
  id,
  place_id: 7,
  place_name: 'Cliff Walk',
  image_url: `/uploads/photo-${id}.jpg`,
  created_at: '2026-11-27T10:00:00',
  user_id: 40 + id,
  pending: true,
  verdict: 'uncertain',
  client: null,
  scores: { drawings: 0, hentai: 0.1, neutral: 0.5, porn: 0.3, sexy: 0.1 },
  flags: [],
  reports: 0,
  ...over,
});

const HELD = item(21);
const REPORTED = item(20, { pending: false, verdict: 'safe', reports: 2 });
const GIF = item(19, { image_url: '/uploads/loop.gif', verdict: 'unchecked', user_id: null });

function deferred<T>() {
  let resolve!: (v: T) => void;
  let reject!: (e: unknown) => void;
  const promise = new Promise<T>((res, rej) => { resolve = res; reject = rej; });
  return { promise, resolve, reject };
}

// The page links to the Moderation Centre, so it needs a router above it;
// rendered bare, the Link throws.
const renderPage = () => render(
  <MemoryRouter><ToastProvider><PhotoReview /></ToastProvider></MemoryRouter>,
);

const card = async (id: number) => {
  const img = await screen.findByAltText(new RegExp(`Traveller photo #${id} `));
  return img.closest<HTMLElement>('[data-photo]')!;
};

beforeEach(() => {
  mocks.getPhotoReview.mockReset();
  mocks.approveReviewedPhoto.mockReset();
  mocks.rejectReviewedPhoto.mockReset();
  mocks.getPhotoReview.mockResolvedValue([HELD, REPORTED, GIF]);
  mocks.approveReviewedPhoto.mockResolvedValue({ status: 'approved', id: HELD.id });
  mocks.rejectReviewedPhoto.mockResolvedValue({ status: 'rejected', id: HELD.id });
});

describe('reasonFor', () => {
  it('says why each photo is waiting', () => {
    expect(reasonFor(HELD)).toBe('Check was unsure');
    expect(reasonFor(REPORTED)).toBe('Reported ×2');
    expect(reasonFor(GIF)).toBe('Server check unavailable');
    expect(reasonFor(item(1, { verdict: 'safe', client: 'uncertain' }))).toBe('App check was unsure');
    expect(reasonFor(item(2, { verdict: 'safe', reports: 3 }))).toBe('Reported ×3');
    // Each check says which category it held the photo for.
    expect(reasonFor(item(3, { flags: ['violence'] }))).toBe('Possible violence');
    expect(reasonFor(item(4, { flags: ['sexual', 'nudity'] })))
      .toBe('Possible nudity · Possible sexual content');
    expect(reasonFor(item(6, { pending: false, reports: 3, report_reasons: [
      { reason: 'Wrong place', count: 2 }, { reason: 'Spam', count: 1 }] })))
      .toBe('Reported ×3: Wrong place, Spam');
    expect(reasonFor(item(5, { flags: ['violence'], reports: 1 })))
      .toBe('Possible violence · Reported ×1');
  });
});

describe('PhotoReview', () => {
  it('lists what is waiting, with the reason, the spot and the account, never an address', async () => {
    renderPage();
    const held = await card(HELD.id);
    expect(within(held).getByText('Check was unsure')).toBeInTheDocument();
    expect(within(held).getByText(/Cliff Walk · #21 · account 61 · 2026-11-27 · hidden/)).toBeInTheDocument();
    const img = within(held).getByRole('img') as HTMLImageElement;
    expect(img.src).toMatch(/\/uploads\/photo-21_md\.webp$/);
    const reported = await card(REPORTED.id);
    expect(within(reported).getByText(/· visible$/)).toBeInTheDocument();
    const gif = await card(GIF.id);
    expect((within(gif).getByRole('img') as HTMLImageElement).src).toMatch(/\/uploads\/loop\.gif$/);
    expect(within(gif).getByText(/no account/)).toBeInTheDocument();
    expect(screen.getByTestId('review-count')).toHaveTextContent('3');
    expect(screen.queryByText(/@/)).not.toBeInTheDocument();
  });

  it('approves a photo and reloads the queue', async () => {
    const user = userEvent.setup();
    renderPage();
    const held = await card(HELD.id);
    mocks.getPhotoReview.mockResolvedValue([REPORTED, GIF]);
    await user.click(within(held).getByRole('button', { name: 'Approve photo #21' }));
    expect(mocks.approveReviewedPhoto).toHaveBeenCalledWith(21);
    await waitFor(() => expect(screen.queryByAltText(/Traveller photo #21 /)).not.toBeInTheDocument());
    expect(await screen.findByText('Photo approved')).toBeInTheDocument();
  });

  it('asks before rejecting, and Cancel rejects nothing', async () => {
    const user = userEvent.setup();
    renderPage();
    const held = await card(HELD.id);
    await user.click(within(held).getByRole('button', { name: 'Reject photo #21' }));
    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByText(/cannot be undone/)).toBeInTheDocument();
    await user.click(within(dialog).getByRole('button', { name: /cancel/i }));
    expect(mocks.rejectReviewedPhoto).not.toHaveBeenCalled();

    await user.click(within(held).getByRole('button', { name: 'Reject photo #21' }));
    await user.click(within(await screen.findByRole('dialog')).getByRole('button', { name: 'Reject' }));
    expect(mocks.rejectReviewedPhoto).toHaveBeenCalledWith(21);
  });

  it('a failed load is an error with a retry, never "nothing waiting"', async () => {
    const user = userEvent.setup();
    mocks.getPhotoReview.mockRejectedValueOnce(new Error('offline'));
    renderPage();
    expect(await screen.findByText(/could not be loaded/i)).toBeInTheDocument();
    expect(screen.queryByText('Nothing waiting for review.')).not.toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: /retry|try again/i }));
    expect(await card(HELD.id)).toBeInTheDocument();
  });

  it('a late answer never replaces a newer one', async () => {
    const user = userEvent.setup();
    mocks.getPhotoReview.mockResolvedValueOnce([HELD, REPORTED]);
    const older = deferred<PhotoReviewItem[]>();
    const newer = deferred<PhotoReviewItem[]>();
    mocks.getPhotoReview.mockReturnValueOnce(older.promise);
    mocks.getPhotoReview.mockReturnValueOnce(newer.promise);
    renderPage();
    // Two approvals in quick succession: two reloads in flight at once.
    await user.click(within(await card(HELD.id)).getByRole('button', { name: 'Approve photo #21' }));
    await user.click(within(await card(REPORTED.id)).getByRole('button', { name: 'Approve photo #20' }));
    await waitFor(() => expect(mocks.getPhotoReview).toHaveBeenCalledTimes(3));
    newer.resolve([]);
    expect(await screen.findByText('Nothing waiting for review.')).toBeInTheDocument();
    // The older reload answers last, with a list from before the second
    // approval: it must not bring that photo back.
    older.resolve([REPORTED]);
    await new Promise(r => setTimeout(r, 20));
    expect(screen.getByText('Nothing waiting for review.')).toBeInTheDocument();
    expect(screen.queryByAltText(/Traveller photo #20 /)).not.toBeInTheDocument();
  });

  it('sends an admin looking for reports to the Moderation Centre', async () => {
    renderPage();
    const link = await screen.findByRole('link', { name: 'Moderation Centre' });
    expect(link).toHaveAttribute('href', '/moderation');
    // The flat Reports tab is gone: nothing here offers it any more.
    expect(screen.queryByRole('button', { name: 'Reports' })).not.toBeInTheDocument();
  });

  it('an empty queue says so', async () => {
    mocks.getPhotoReview.mockResolvedValue([]);
    renderPage();
    expect(await screen.findByText('Nothing waiting for review.')).toBeInTheDocument();
    expect(screen.getByTestId('review-count')).toHaveTextContent('0');
  });
});
