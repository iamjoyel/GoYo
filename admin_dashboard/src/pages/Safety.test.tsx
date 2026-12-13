import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import Safety from './Safety';
import { auth } from '../auth';
import type {
  ModerationAction, ModerationAppeal, SafetyReport, SafetyReportDetail,
  SafetyReportList,
} from '../api';

const mocks = vi.hoisted(() => ({
  safetyReports: vi.fn(),
  safetyReport: vi.fn(),
  appeals: vi.fn(),
  moderationActions: vi.fn(),
  updateSafetyReport: vi.fn(),
  viewEvidence: vi.fn(),
  decideAppeal: vi.fn(),
  issueAction: vi.fn(),
  revokeAction: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const REPORT: SafetyReport = {
  id: 12,
  created_at: '2026-11-08T09:00:00',
  source: 'connect',
  reason: 'harassment',
  context: null,
  status: 'Open',
  assigned_to: null,
  reporter: 'a***@example.com',
  reported_email: 'ben@example.com',
  reported_key: null,
  evidence_count: 0,
  evidence_verified: false,
};

const LIST: SafetyReportList = {
  items: [REPORT],
  total: 1,
  page: 1,
  page_size: 25,
  counts: { Open: 1, 'Under review': 0, Actioned: 0, Dismissed: 0 },
};

const DETAIL: SafetyReportDetail = {
  report: REPORT,
  evidence: [],
  subject: {
    reports_total: 1,
    distinct_reporters_30d: 1,
    distinct_reporters_90d: 1,
    verified_evidence: 0,
    signals: {},
    actions: [],
    open_appeals: 0,
  },
};

const APPEAL: ModerationAppeal = {
  id: 5,
  user_email: 'ben@example.com',
  text: 'Please reconsider.',
  status: 'Open',
  created_at: '2026-11-08T10:00:00',
  decided_by: null,
  decided_at: null,
  decision_note: null,
  action: null,
};

beforeEach(() => {
  auth.save({
    user_name: 'goyo_admin', email: 'admin@goyo.com', role: 'Admin', token: 't',
  });
  mocks.safetyReports.mockResolvedValue(LIST);
  mocks.safetyReport.mockResolvedValue(DETAIL);
  mocks.appeals.mockResolvedValue({ items: [APPEAL], total: 1, page: 1, page_size: 100 });
  mocks.moderationActions.mockResolvedValue({ items: [], total: 0, page: 1, page_size: 100 });
});

/**
 * Opening a report was a click on the table row and nothing else, so a
 * keyboard could not do it at all -- on the one page where the decisions
 * are moderation decisions.
 */
describe('reaching a safety report without a mouse', () => {
  it('offers a real, named control in the row', async () => {
    render(<Safety />);
    const open = await screen.findByRole('button', { name: new RegExp(`^Open report #${REPORT.id},`) });
    expect(open).toBeInTheDocument();
    // Reachable by tab, not just reachable by assistive technology.
    open.focus();
    expect(document.activeElement).toBe(open);
  });

  it('opens the report from the keyboard', async () => {
    const press = userEvent.setup();
    render(<Safety />);
    const open = await screen.findByRole('button', { name: new RegExp(`^Open report #${REPORT.id},`) });

    open.focus();
    await press.keyboard('{Enter}');

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('heading', { name: /report #12/i })).toBeInTheDocument();
    expect(mocks.safetyReport).toHaveBeenCalledWith(REPORT.id);
  });

  it('still opens on a click anywhere in the row', async () => {
    // The mouse shortcut is a convenience worth keeping; it just cannot be
    // the only way in.
    const press = userEvent.setup();
    render(<Safety />);
    await screen.findByRole('button', { name: new RegExp(`^Open report #${REPORT.id},`) });

    // Scoped to the row: 'harassment' is also one of the filter options.
    const row = screen.getByText(REPORT.reporter).closest('tr')!;
    await press.click(within(row).getByText('harassment'));

    expect(await screen.findByRole('dialog')).toBeInTheDocument();
  });
});

/**
 * The server has had five moderation action kinds since the case-support
 * work landed; the panel knew four. A `photos_restricted` action -- which is
 * what the Moderation Centre issues when it stops somebody uploading spot
 * photos -- therefore reached `KIND_LABEL` as a key that was not there, and
 * rendered as nothing at all in the Actions table. An action nobody can read
 * is an action nobody can revoke.
 */
describe('the fifth action kind', () => {
  const RESTRICTION: ModerationAction = {
    id: 77,
    subject_email: 'ben@example.com',
    kind: 'photos_restricted',
    category: 'photo',
    reason: 'Uploaded a photo of somebody else.',
    internal_note: null,
    report_ids: [],
    actor: 'admin@goyo.com',
    created_at: '2026-12-08T09:00:00',
    expires_at: null,
    revoked_at: null,
    revoke_reason: null,
    revoked_by: null,
    live: true,
  };

  it('names a photo restriction in the Actions table', async () => {
    mocks.moderationActions.mockResolvedValue({
      items: [RESTRICTION], total: 1, page: 1, page_size: 100,
    });
    const press = userEvent.setup();
    render(<Safety />);

    await press.click(screen.getByRole('button', { name: 'Actions' }));

    const row = await screen.findByText(RESTRICTION.subject_email);
    expect(within(row.closest('tr')!).getByText(/Photo uploads restricted/))
      .toBeInTheDocument();
  });

  it('offers it on the form that issues an action', async () => {
    const press = userEvent.setup();
    render(<Safety />);
    const open = await screen.findByRole('button', { name: new RegExp(`^Open report #${REPORT.id},`) });

    open.focus();
    await press.keyboard('{Enter}');
    const dialog = await screen.findByRole('dialog');

    // Selectable, not merely present: the whole point is that an admin can
    // reach for it from the page where the other four already live.
    await press.selectOptions(within(dialog).getByLabelText('Action'), 'photos_restricted');
    expect(within(dialog).getByLabelText('Action')).toHaveDisplayValue('Photo uploads restricted');
  });
});

describe('reaching an appeal without a mouse', () => {
  it('offers a real, named control in the row', async () => {
    // The sibling table: the finding named only the reports one, and fixing
    // that alone would have left the decision that is actually final
    // mouse-only.
    const press = userEvent.setup();
    render(<Safety />);
    await screen.findByRole('button', { name: new RegExp(`^Open report #${REPORT.id},`) });

    await press.click(screen.getByRole('button', { name: /^appeals$/i }));

    const open = await screen.findByRole('button', { name: new RegExp(`^Open appeal #${APPEAL.id},`) });
    open.focus();
    expect(document.activeElement).toBe(open);
  });

  it('opens the appeal from the keyboard', async () => {
    const press = userEvent.setup();
    render(<Safety />);
    await screen.findByRole('button', { name: new RegExp(`^Open report #${REPORT.id},`) });
    await press.click(screen.getByRole('button', { name: /^appeals$/i }));
    const open = await screen.findByRole('button', { name: new RegExp(`^Open appeal #${APPEAL.id},`) });

    open.focus();
    await press.keyboard('{Enter}');

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('heading', { name: /appeal #5/i })).toBeInTheDocument();
  });
});
