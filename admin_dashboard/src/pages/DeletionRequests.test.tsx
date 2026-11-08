import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { DeletionRequests } from './DeletionRequests';
import type { DeletionRequest } from '../api';

const mocks = vi.hoisted(() => ({
  getDeletionRequests: vi.fn(),
  updateDeletionRequestStatus: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  // strictApi, not `{ ...actual.api, ...mocks }`: anything this file forgets
  // to stub must fail here rather than quietly reach the network.
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const PENDING: DeletionRequest = {
  id: 7,
  user: 'ben',
  email: 'ben@example.com',
  reason: 'No longer travelling.',
  date: '2026-11-01',
  status: 'Pending',
};

beforeEach(() => {
  mocks.getDeletionRequests.mockResolvedValue([PENDING]);
  mocks.updateDeletionRequestStatus.mockResolvedValue({});
});

/**
 * Audit finding B6. Approve had always asked; Reject acted on one click,
 * although it is the refusal of an erasure request — the person is told no
 * and has to ask again, and these carry a legal clock.
 */
describe('rejecting a deletion request', () => {
  it('asks first and sends nothing until confirmed', async () => {
    const press = userEvent.setup();
    render(<DeletionRequests />);

    await press.click(await screen.findByRole('button', { name: /^reject$/i }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('heading', { name: /reject deletion request/i }))
      .toBeInTheDocument();
    // The person, not just "this request".
    expect(within(dialog).getByText(/ben@example\.com/)).toBeInTheDocument();
    expect(mocks.updateDeletionRequestStatus).not.toHaveBeenCalled();
  });

  it('sends the rejection once confirmed', async () => {
    const press = userEvent.setup();
    render(<DeletionRequests />);
    await press.click(await screen.findByRole('button', { name: /^reject$/i }));

    const dialog = await screen.findByRole('dialog');
    await press.click(within(dialog).getByRole('button', { name: /reject request/i }));

    await waitFor(() =>
      expect(mocks.updateDeletionRequestStatus).toHaveBeenCalledWith(PENDING.id, 'Rejected'));
  });

  it('cancelling leaves the request alone', async () => {
    const press = userEvent.setup();
    render(<DeletionRequests />);
    await press.click(await screen.findByRole('button', { name: /^reject$/i }));

    const dialog = await screen.findByRole('dialog');
    await press.click(within(dialog).getByRole('button', { name: /cancel/i }));

    expect(mocks.updateDeletionRequestStatus).not.toHaveBeenCalled();
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
  });
});

describe('approving a deletion request', () => {
  it('still asks first', async () => {
    // This one was already confirmed; the test is here so the pair cannot
    // drift apart again in the other direction.
    const press = userEvent.setup();
    render(<DeletionRequests />);

    await press.click(await screen.findByRole('button', { name: /^approve$/i }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('heading', { name: /approve deletion request/i }))
      .toBeInTheDocument();
    expect(mocks.updateDeletionRequestStatus).not.toHaveBeenCalled();
  });
});

describe('the queue', () => {
  it('tells a failed load from an empty queue', async () => {
    // "No deletion requests." for a request that never arrived is the worst
    // version of this bug: these have a legal clock on them.
    mocks.getDeletionRequests.mockRejectedValue(new Error('network down'));
    render(<DeletionRequests />);

    expect(await screen.findByText(/could not be loaded/i)).toBeInTheDocument();
    expect(screen.queryByText(/no deletion requests/i)).not.toBeInTheDocument();
  });

  it('offers no decision buttons on a request already settled', async () => {
    mocks.getDeletionRequests.mockResolvedValue([{ ...PENDING, status: 'Approved' }]);
    render(<DeletionRequests />);

    await screen.findByText(PENDING.email);
    expect(screen.queryByRole('button', { name: /^reject$/i })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^approve$/i })).not.toBeInTheDocument();
  });
});
