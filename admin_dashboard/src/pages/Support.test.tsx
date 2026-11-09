import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import Support from './Support';
import type {
  SupportListResponse, SupportThreadDetail, SupportThreadSummary,
} from '../api';

const mocks = vi.hoisted(() => ({
  supportThreads: vi.fn(),
  supportThread: vi.fn(),
  supportReply: vi.fn(),
  updateSupportThread: vi.fn(),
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
  assignee_email: null,
});

const ANA = summary('ana@example.com', 'Ana');
const BEN = summary('ben@example.com', 'Ben');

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
