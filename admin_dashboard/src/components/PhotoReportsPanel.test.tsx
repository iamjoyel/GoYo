import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { PhotoReview } from '../pages/PhotoReview';
import { PhotoReportsPanel } from './PhotoReportsPanel';
import { ToastProvider } from './Toast';
import type { PhotoReport, PhotoReportList } from '../api';

const mocks = vi.hoisted(() => ({
  getPhotoReview: vi.fn(),
  getPhotoReports: vi.fn(),
  replyToPhotoReport: vi.fn(),
  settlePhotoReport: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const report = (id: number, over: Partial<PhotoReport> = {}): PhotoReport => ({
  id,
  reason: 'legal',
  reason_label: 'Copyright or legal issue',
  created_at: '2026-12-03T10:00:00',
  outcome: null,
  photo_id: 5,
  image_url: '/uploads/photo-5.jpg',
  place_name: 'Cliff Walk',
  reporter_id: 42,
  reporter_name: 'ada_travels',
  reply: null,
  replied_at: null,
  settled: false,
  ...over,
});

const list = (reports: PhotoReport[], over: Partial<PhotoReportList> = {}): PhotoReportList => ({
  reports, total: reports.length, waiting: reports.length, page: 1, page_size: 50, ...over,
});

const OPEN = report(2);
const GONE = report(1, {
  reason_label: 'Wrong place', outcome: 'removed', photo_id: null, image_url: null, reporter_name: null,
});

const renderPanel = () => render(<ToastProvider><PhotoReportsPanel /></ToastProvider>);
const row = async (id: number) =>
  (await screen.findByRole('button', { name: `Reply to report #${id}` })).closest<HTMLElement>('[data-report]')!;

beforeEach(() => {
  Object.values(mocks).forEach(m => m.mockReset());
  mocks.getPhotoReview.mockResolvedValue([]);
  mocks.getPhotoReports.mockResolvedValue(list([OPEN, GONE]));
  mocks.replyToPhotoReport.mockResolvedValue({ status: 'sent', id: 2 });
});

describe('PhotoReportsPanel', () => {
  it('is a section of Photo review, opened when asked for', async () => {
    const user = userEvent.setup();
    render(<ToastProvider><PhotoReview /></ToastProvider>);
    expect(await screen.findByText('Nothing waiting for review.')).toBeInTheDocument();
    expect(mocks.getPhotoReports).not.toHaveBeenCalled();
    await user.click(screen.getByRole('button', { name: 'Reports' }));
    expect(await row(OPEN.id)).toBeInTheDocument();
  });

  it('shows the reason, the spot and who reported it, also when the photo is gone', async () => {
    renderPanel();
    const open = await row(OPEN.id);
    expect(within(open).getByText('Copyright or legal issue')).toBeInTheDocument();
    expect(open).toHaveTextContent('Cliff Walk · reported by ada_travels · 2026-12-03 · not decided yet');
    expect((within(open).getByRole('img') as HTMLImageElement).src).toMatch(/photo-5_th\.webp$/);
    const gone = await row(GONE.id);
    expect(gone).toHaveTextContent('Photo gone');
    expect(gone).toHaveTextContent('reported by account 42');
    expect(gone).toHaveTextContent('photo removed');
    expect(mocks.getPhotoReports).toHaveBeenCalledWith(true, 1);
    expect(screen.queryByText(/@/)).not.toBeInTheDocument();
  });

  it('replies to that report and reloads the list', async () => {
    const user = userEvent.setup();
    renderPanel();
    await user.click(within(await row(OPEN.id)).getByRole('button', { name: /^Reply to/ }));
    const dialog = await screen.findByRole('dialog', { name: /reply to ada_travels/i });
    const sendButton = within(dialog).getByRole('button', { name: 'Send reply' });
    expect(sendButton).toBeDisabled();
    await user.type(within(dialog).getByRole('textbox'), '  Removed, thank you.  ');
    mocks.getPhotoReports.mockResolvedValue(list([GONE]));
    await user.click(sendButton);
    expect(mocks.replyToPhotoReport).toHaveBeenCalledWith(2, 'Removed, thank you.');
    expect(await screen.findByText('Reply sent')).toBeInTheDocument();
    await waitFor(() => expect(screen.queryByRole('button', { name: 'Reply to report #2' })).not.toBeInTheDocument());
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('a reply that fails keeps what was typed', async () => {
    const user = userEvent.setup();
    mocks.replyToPhotoReport.mockRejectedValueOnce(new Error('offline'));
    renderPanel();
    await user.click(within(await row(OPEN.id)).getByRole('button', { name: /^Reply to/ }));
    await user.type(screen.getByRole('textbox'), 'Thank you.');
    await user.click(screen.getByRole('button', { name: 'Send reply' }));
    await waitFor(() => expect(screen.getByRole('button', { name: 'Send reply' })).toBeEnabled());
    expect(screen.getByRole('textbox')).toHaveValue('Thank you.');
  });

  it('opens ready to type, and keeps the words if it is closed by accident', async () => {
    const user = userEvent.setup();
    renderPanel();
    await user.click(within(await row(OPEN.id)).getByRole('button', { name: /^Reply to/ }));
    // No click into the box first: focus is already there.
    await user.keyboard('Thank you for telling us');
    expect(screen.getByRole('textbox')).toHaveValue('Thank you for telling us');
    await user.click(screen.getByRole('button', { name: 'Cancel' }));
    await user.click(within(await row(OPEN.id)).getByRole('button', { name: /^Reply to/ }));
    expect(screen.getByRole('textbox')).toHaveValue('Thank you for telling us');
    // Another traveller's report never opens with those words in it.
    await user.click(screen.getByRole('button', { name: 'Cancel' }));
    await user.click(within(await row(GONE.id)).getByRole('button', { name: /^Reply to/ }));
    expect(screen.getByRole('textbox')).toHaveValue('');
  });

  it('a report that needs no answer comes off the list, and can still be answered', async () => {
    const user = userEvent.setup();
    mocks.settlePhotoReport.mockResolvedValue({ status: 'settled', id: 2 });
    renderPanel();
    await row(OPEN.id);
    mocks.getPhotoReports.mockResolvedValue(list([GONE]));
    await user.click(screen.getByRole('button', { name: 'No reply needed for report #2' }));
    expect(mocks.settlePhotoReport).toHaveBeenCalledWith(2);
    await waitFor(() => expect(screen.queryByRole('button', { name: 'Reply to report #2' })).not.toBeInTheDocument());
    mocks.getPhotoReports.mockResolvedValue(list([report(2, { settled: true, outcome: 'kept', photo_id: null })]));
    await user.click(screen.getByRole('button', { name: 'All reports' }));
    expect(await row(2)).toHaveTextContent('photo kept, since deleted');
    expect(screen.queryByRole('button', { name: /^No reply needed/ })).not.toBeInTheDocument();
  });

  it('a reply over the limit cannot be sent', async () => {
    const user = userEvent.setup();
    renderPanel();
    await user.click(within(await row(OPEN.id)).getByRole('button', { name: /^Reply to/ }));
    await user.click(screen.getByRole('textbox'));
    await user.paste('x'.repeat(601));
    expect(screen.getByText(/601 of 600/)).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Send reply' })).toBeDisabled();
  });

  it('All reports shows the answered ones with their reply', async () => {
    const user = userEvent.setup();
    renderPanel();
    await row(OPEN.id);
    mocks.getPhotoReports.mockResolvedValue(list([
      report(3, { reply: 'We removed it.', replied_at: '2026-12-04T09:00:00', outcome: 'removed' })]));
    await user.click(screen.getByRole('button', { name: 'All reports' }));
    expect(mocks.getPhotoReports).toHaveBeenLastCalledWith(false, 1);
    expect(await screen.findByText(/We removed it\./)).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^Reply to report/ })).not.toBeInTheDocument();
  });

  it('a late answer for the other filter is never shown under this one', async () => {
    const user = userEvent.setup();
    let late!: (v: PhotoReportList) => void;
    mocks.getPhotoReports.mockReturnValueOnce(new Promise<PhotoReportList>(r => { late = r; }));
    mocks.getPhotoReports.mockResolvedValueOnce(list([]));
    renderPanel();
    await user.click(screen.getByRole('button', { name: 'All reports' }));
    expect(await screen.findByText('No reports yet.')).toBeInTheDocument();
    late(list([OPEN]));
    await new Promise(r => setTimeout(r, 20));
    expect(screen.getByText('No reports yet.')).toBeInTheDocument();
  });

  it('a failed load is an error with a retry, never "every report answered"', async () => {
    const user = userEvent.setup();
    mocks.getPhotoReports.mockRejectedValueOnce(new Error('offline'));
    renderPanel();
    expect(await screen.findByText(/could not be loaded/i)).toBeInTheDocument();
    expect(screen.queryByText('Every report has been answered.')).not.toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: /retry|try again/i }));
    expect(await row(OPEN.id)).toBeInTheDocument();
  });

  it('steps back when the last report on a later page was answered', async () => {
    const user = userEvent.setup();
    mocks.getPhotoReports.mockResolvedValue(list([OPEN], { total: 51 }));
    renderPanel();
    await row(OPEN.id);
    // The total still counts a second page whose rows have just gone.
    mocks.getPhotoReports.mockResolvedValueOnce(list([], { total: 51, page: 2 }));
    mocks.getPhotoReports.mockResolvedValue(list([OPEN], { total: 50 }));
    await user.click(screen.getByRole('button', { name: 'Next' }));
    await waitFor(() => expect(mocks.getPhotoReports).toHaveBeenLastCalledWith(true, 1));
    expect(await row(OPEN.id)).toBeInTheDocument();
  });
});
