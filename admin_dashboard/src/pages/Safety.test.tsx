import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Link, MemoryRouter } from 'react-router-dom';
import Safety from './Safety';
import { auth } from '../auth';
import { API_ORIGIN } from '../api';
import type {
  ModerationAction, ModerationAppeal, SafetyEvidenceItem, SafetyGroup, SafetyReport,
  SafetyReportDetail, SafetyReportList,
} from '../api';
import { PermsContext } from '../components/perms-context';
import { ToastProvider } from '../components/Toast';
import type { AdminPermission } from '../lib/permissions';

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
  moderateGroup: vi.fn(),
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
  vi.clearAllMocks();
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
    render(<MemoryRouter><Safety /></MemoryRouter>);
    const open = await screen.findByRole('button', { name: new RegExp(`^Open report #${REPORT.id},`) });
    expect(open).toBeInTheDocument();
    // Reachable by tab, not just reachable by assistive technology.
    open.focus();
    expect(document.activeElement).toBe(open);
  });

  it('opens the report from the keyboard', async () => {
    const press = userEvent.setup();
    render(<MemoryRouter><Safety /></MemoryRouter>);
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
    render(<MemoryRouter><Safety /></MemoryRouter>);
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
    render(<MemoryRouter><Safety /></MemoryRouter>);

    await press.click(screen.getByRole('button', { name: 'Actions' }));

    const row = await screen.findByText(RESTRICTION.subject_email);
    expect(within(row.closest('tr')!).getByText(/Photo uploads restricted/))
      .toBeInTheDocument();
  });

  it('offers it on the form that issues an action', async () => {
    const press = userEvent.setup();
    render(<MemoryRouter><Safety /></MemoryRouter>);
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
    render(<MemoryRouter><Safety /></MemoryRouter>);
    await screen.findByRole('button', { name: new RegExp(`^Open report #${REPORT.id},`) });

    await press.click(screen.getByRole('button', { name: /^appeals$/i }));

    const open = await screen.findByRole('button', { name: new RegExp(`^Open appeal #${APPEAL.id},`) });
    open.focus();
    expect(document.activeElement).toBe(open);
  });

  it('opens the appeal from the keyboard', async () => {
    const press = userEvent.setup();
    render(<MemoryRouter><Safety /></MemoryRouter>);
    await screen.findByRole('button', { name: new RegExp(`^Open report #${REPORT.id},`) });
    await press.click(screen.getByRole('button', { name: /^appeals$/i }));
    const open = await screen.findByRole('button', { name: new RegExp(`^Open appeal #${APPEAL.id},`) });

    open.focus();
    await press.keyboard('{Enter}');

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('heading', { name: /appeal #5/i })).toBeInTheDocument();
  });
});

/**
 * A report can be about a group chat: something said in it, its name or its
 * photo. The window then shows the group as it is now, with the three things a
 * moderator can do to it, and names the evidence for what it is: what the
 * server had stored, not what the reporter sent.
 */
describe('a report about a group', () => {
  const PHOTO = '/uploads/group.jpg';
  const GROUP: SafetyGroup = {
    name: 'Bad taste', photo_url: PHOTO, people: 3, closed: false, erased: false,
  };
  const ERASED: SafetyGroup = {
    name: null, photo_url: null, people: null, closed: null, erased: true,
  };
  const ABOUT_GROUP: SafetyReport = { ...REPORT, group_id: 7, context: 'group_name' };
  const WHY = 'The name insults other travellers.';

  const refusal = (status: number, detail: unknown) => Object.assign(
    new Error(`Request failed with status code ${status}`),
    { isAxiosError: true, response: { status, data: { detail } } });

  const evidence = (kind: string, text: string | null = null): SafetyEvidenceItem => ({
    id: 1, kind, sent_at: null, sig_valid: false, recipient_bound: false,
    text, readable: true, sig_recheck: false,
  });

  /** Open the report, as an admin who holds `permissions`. */
  const open = async (
    over: Partial<SafetyReportDetail> = {},
    permissions: AdminPermission[] = ['account.restrict'],
  ) => {
    mocks.safetyReport.mockResolvedValue({ ...DETAIL, report: ABOUT_GROUP, group: GROUP, ...over });
    const press = userEvent.setup();
    render(
      <ToastProvider>
        <PermsContext.Provider value={{
          me: null, permissions, can: perm => permissions.includes(perm), role: null,
        }}>
          <MemoryRouter><Safety /></MemoryRouter>
        </PermsContext.Provider>
      </ToastProvider>,
    );
    await press.click(await screen.findByRole('button', { name: /^Open report #12,/ }));
    await screen.findByText('Allegation');
    return press;
  };

  const block = () => within(screen.getByRole('group', { name: 'Group' }));
  const button = (name: string) => block().getByRole('button', { name });
  const asked = () => within(screen.getByRole('dialog', { name: /\?$/ }));
  const reasonBox = () => asked().getByRole('textbox', { name: /^Reason/ });

  /** Press one of the three, say why, and confirm. */
  const take = async (
    press: ReturnType<typeof userEvent.setup>, name: string, confirm: string, why = WHY,
  ) => {
    await press.click(button(name));
    await press.type(reasonBox(), why);
    await press.click(asked().getByRole('button', { name: confirm }));
  };

  it('shows the group as it is now', async () => {
    await open();
    expect(block().getByText('Bad taste')).toBeInTheDocument();
    expect(block().getByText(/3 people/)).toBeInTheDocument();
    expect(block().getByRole('img', { name: "The group's photo now" }))
      .toHaveAttribute('src', `${API_ORIGIN}${PHOTO}`);
  });

  it.each([
    ['no group', { report: { ...REPORT, group_id: null }, group: null }],
    ['a server from before groups', { report: REPORT, group: undefined }],
  ])('draws no block for %s', async (_, over) => {
    await open(over);
    expect(screen.queryByRole('group', { name: 'Group' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /group/i })).not.toBeInTheDocument();
    expect(screen.getByText('Take action on ben@example.com')).toBeInTheDocument();
  });

  it.each([
    ['Reset name…', 'Reset name', 'reset-name', { ...GROUP, name: 'Group' }, 'Name reset'],
    ['Reset photo…', 'Reset photo', 'reset-photo', { ...GROUP, photo_url: null }, 'Photo reset'],
    ['Close group…', 'Close group', 'close', { ...GROUP, closed: true }, 'Group closed'],
  ])('%s asks for a reason, sends it and shows the answer', async (name, confirm, action, now, said) => {
    // What was on the screen goes along, so nothing else is taken off.
    const shown = { 'reset-name': GROUP.name, 'reset-photo': PHOTO }[action];
    mocks.moderateGroup.mockResolvedValue({ changed: true, group: now });
    const press = await open();
    await press.click(button(name));
    const go = asked().getByRole('button', { name: confirm });
    await press.type(reasonBox(), '  too short ');
    expect(go).toBeDisabled();
    await press.clear(reasonBox());
    await press.type(reasonBox(), `  ${WHY} `);
    await press.click(go);

    expect(await screen.findByText(said)).toBeInTheDocument();
    expect(mocks.moderateGroup.mock.calls).toEqual([
      [7, action, { report_id: 12, reason: WHY, ...(shown ? { shown } : {}) }]]);
    expect(screen.queryByRole('dialog', { name: /\?$/ })).not.toBeInTheDocument();
    expect(button(name)).toBeDisabled();
    // The button that was pressed can no longer take the focus back.
    expect(screen.getByRole('group', { name: 'Group' })).toHaveFocus();
  });

  it('warns what not to write, and what closing does', async () => {
    const press = await open();
    await press.click(button('Close group…'));
    expect(asked().getByText(/Nobody can open this group any more/)).toHaveTextContent(
      /erased after 30 days/);
    expect(reasonBox()).toHaveAccessibleDescription(/no personal details or message text/i);
    expect(reasonBox()).toHaveAccessibleDescription(/audit log/i);
    await press.click(asked().getByRole('button', { name: 'Cancel' }));
    expect(button('Close group…')).toHaveFocus();
    expect(mocks.moderateGroup).not.toHaveBeenCalled();
  });

  it.each([
    [{ ...GROUP, closed: true }, ['Reset name…', 'Reset photo…', 'Close group…'], /is closed/],
    [{ ...GROUP, name: 'Group' }, ['Reset name…'], /already “Group”/],
    [{ ...GROUP, photo_url: null }, ['Reset photo…'], /has no photo/],
  ])('holds a button with nothing to do, and says why', async (group, held, why) => {
    await open({ group });
    for (const name of ['Reset name…', 'Reset photo…', 'Close group…']) {
      if (held.includes(name)) {
        expect(button(name)).toBeDisabled();
        expect(button(name)).toHaveAccessibleDescription(why);
      } else {
        expect(button(name)).toBeEnabled();
      }
    }
  });

  it('says that a group is erased, and offers nothing', async () => {
    await open({ group: ERASED });
    expect(block().getByText(/no longer exists/)).toBeInTheDocument();
    expect(block().queryByRole('button')).not.toBeInTheDocument();
    expect(block().queryByText(/people|null/)).not.toBeInTheDocument();
  });

  it('says that a name and photo are kept from an admin who may not see them', async () => {
    await open({ group: { ...GROUP, name: null, photo_url: null } }, ['case.view']);
    expect(block().getByText(/^Its name and photo are only shown to admins who may view evidence/))
      .toBeInTheDocument();
    expect(block().getByText(/3 people/)).toBeInTheDocument();
    expect(block().queryByText(/no longer exists|no photo|null/)).not.toBeInTheDocument();
  });

  it('sends what was on the screen when the dialog opened, and not what came since', async () => {
    const press = await open();
    mocks.moderateGroup.mockRejectedValue(refusal(409, 'This was changed just now. Please look again.'));
    mocks.safetyReport.mockResolvedValue({
      ...DETAIL, report: ABOUT_GROUP, group: { ...GROUP, name: 'Skye trip' },
    });
    await take(press, 'Reset name…', 'Reset name');
    expect(await block().findByText('Skye trip')).toBeInTheDocument();
    // Nobody has looked at the new name yet: the dialog is over it.
    await press.click(asked().getByRole('button', { name: 'Reset name' }));
    expect(mocks.moderateGroup.mock.calls.map(call => call[2].shown)).toEqual(['Bad taste', 'Bad taste']);
  });

  it('does not carry a reason from one action into the next', async () => {
    const press = await open();
    await press.click(button('Reset name…'));
    await press.type(reasonBox(), WHY);
    await press.click(asked().getByRole('button', { name: 'Cancel' }));
    await press.click(button('Close group…'));
    expect(reasonBox()).toHaveValue('');
    expect(asked().getByRole('button', { name: 'Close group' })).toBeDisabled();
  });

  it('closes the dialog alone on Escape, whatever was loaded meanwhile', async () => {
    let late: (value: SafetyReportList) => void = () => {};
    mocks.updateSafetyReport.mockResolvedValue(ABOUT_GROUP);
    const press = await open();
    mocks.safetyReports.mockReturnValue(new Promise(done => { late = done; }));
    await press.selectOptions(screen.getByLabelText('Status'), 'Under review');
    await waitFor(() => expect(mocks.safetyReports).toHaveBeenCalledTimes(2));
    await press.click(button('Close group…'));
    const listeners = vi.spyOn(window, 'addEventListener');
    await act(async () => late({ ...LIST, total: 2 }));
    // Only the dialog listens anew. Had the report done so too, it would come
    // after the dialog, and in a browser find itself on top once that is gone.
    expect(listeners.mock.calls.filter(([type]) => type === 'keydown')).toHaveLength(1);
    listeners.mockRestore();
    await press.keyboard('{Escape}');
    expect(screen.queryByRole('dialog', { name: /\?$/ })).not.toBeInTheDocument();
    expect(screen.getByRole('dialog', { name: 'Report #12' })).toBeInTheDocument();
  });

  it('keeps the dialog and its refusal when the report cannot be loaded again', async () => {
    let fail: (err: unknown) => void = () => {};
    mocks.updateSafetyReport.mockResolvedValue(ABOUT_GROUP);
    mocks.moderateGroup.mockRejectedValue(refusal(403, 'Not with your role.'));
    const press = await open();
    mocks.safetyReport.mockReturnValueOnce(new Promise((_, no) => { fail = no; }));
    await press.selectOptions(screen.getByLabelText('Status'), 'Under review');
    await waitFor(() => expect(mocks.safetyReport).toHaveBeenCalledTimes(2));
    await press.click(button('Reset name…'));
    await press.type(reasonBox(), WHY);
    await act(async () => fail(refusal(500, 'Down')));
    expect(reasonBox()).toHaveValue(WHY);
    expect(screen.getByText('Down')).toBeInTheDocument();
    await press.click(asked().getByRole('button', { name: 'Reset name' }));
    expect(await asked().findByRole('alert')).toHaveTextContent('Not with your role.');
  });

  it('shows what a save changed, though looking at the group again failed', async () => {
    let late: (value: SafetyReportDetail) => void = () => {};
    mocks.updateSafetyReport.mockResolvedValue(ABOUT_GROUP);
    mocks.moderateGroup.mockRejectedValue(refusal(500, 'Down'));
    const press = await open();
    mocks.safetyReport.mockReturnValueOnce(new Promise(done => { late = done; }))
      .mockRejectedValue(refusal(500, 'Down'));
    await press.selectOptions(screen.getByLabelText('Status'), 'Under review');
    await waitFor(() => expect(mocks.safetyReport).toHaveBeenCalledTimes(2));
    await take(press, 'Reset name…', 'Reset name');
    await waitFor(() => expect(mocks.safetyReport).toHaveBeenCalledTimes(3));
    await act(async () => late({
      ...DETAIL, report: { ...ABOUT_GROUP, status: 'Under review' }, group: GROUP,
    }));
    expect(screen.getByLabelText('Status')).toHaveValue('Under review');
  });

  it('offers nothing to an admin who may not restrict', async () => {
    await open({}, ['case.view']);
    expect(block().getByText('Bad taste')).toBeInTheDocument();
    expect(block().queryByRole('button')).not.toBeInTheDocument();
    expect(block().getByText(/Your admin role may read this report/)).toBeInTheDocument();
  });

  it.each([
    ["the server's own words", refusal(422, "That report isn't about this group."),
      "That report isn't about this group."],
    ['a list of faults', refusal(422, [{ msg: 'x' }]), /status code 422/],
    ['no answer', Object.assign(new Error('Network Error'), { isAxiosError: true }),
      /Could not reach the server/],
  ])('shows a failure with %s, and keeps the reason', async (_, err, said) => {
    mocks.moderateGroup.mockRejectedValue(err);
    const press = await open();
    await take(press, 'Reset name…', 'Reset name');
    expect(await asked().findByRole('alert')).toHaveTextContent(said);
    expect(reasonBox()).toHaveValue(WHY);
    expect(screen.queryByText('Name reset')).not.toBeInTheDocument();
    expect(block().getByText('Bad taste')).toBeInTheDocument();
  });

  it('looks again after a refusal, for what the group has become', async () => {
    const press = await open();
    mocks.moderateGroup.mockRejectedValue(refusal(404, 'This group no longer exists.'));
    mocks.safetyReport.mockResolvedValue({ ...DETAIL, report: ABOUT_GROUP, group: ERASED });
    await take(press, 'Reset name…', 'Reset name');
    await waitFor(() => expect(block().queryByRole('button')).not.toBeInTheDocument());
    // The refusal is still there to be read.
    expect(asked().getByRole('alert')).toHaveTextContent('This group no longer exists.');
    await press.click(asked().getByRole('button', { name: 'Cancel' }));
    expect(screen.getByRole('group', { name: 'Group' })).toHaveFocus();
  });

  it('keeps the report and the refusal when looking again fails too', async () => {
    const press = await open();
    mocks.moderateGroup.mockRejectedValue(refusal(500, 'Down'));
    mocks.safetyReport.mockRejectedValue(refusal(500, 'Down'));
    await take(press, 'Reset name…', 'Reset name');
    expect(await asked().findByRole('alert')).toHaveTextContent('Down');
    await waitFor(() => expect(mocks.safetyReport).toHaveBeenCalledTimes(2));
    expect(block().getByText('Bad taste')).toBeInTheDocument();
  });

  it('says so when there was nothing left to do', async () => {
    mocks.moderateGroup.mockResolvedValue({ changed: false, group: { ...GROUP, name: 'Group' } });
    const press = await open();
    await take(press, 'Reset name…', 'Reset name');
    expect(await screen.findByText(/Nothing was left to do/)).toBeInTheDocument();
    expect(screen.queryByText('Name reset')).not.toBeInTheDocument();
    expect(button('Reset name…')).toBeDisabled();
  });

  it('does nothing on a second click, and stays open until the answer', async () => {
    let answer: (value: unknown) => void = () => {};
    mocks.moderateGroup.mockReturnValue(new Promise(done => { answer = done; }));
    const press = await open();
    await take(press, 'Close group…', 'Close group');
    const busy = asked().getByRole('button', { name: 'Closing…' });
    expect(busy).toHaveFocus();
    await press.click(busy);
    await press.click(asked().getByRole('button', { name: 'Close' }));
    expect(asked().getByRole('button', { name: 'Cancel' })).toBeDisabled();
    expect(mocks.moderateGroup).toHaveBeenCalledTimes(1);
    await act(async () => answer({ changed: true, group: { ...GROUP, closed: true } }));
    expect(block().getByText('Closed')).toBeInTheDocument();
  });

  it('does not let an older answer put the group back', async () => {
    let late: (value: SafetyReportDetail) => void = () => {};
    mocks.updateSafetyReport.mockResolvedValue(ABOUT_GROUP);
    mocks.moderateGroup.mockResolvedValue({ changed: true, group: { ...GROUP, closed: true } });
    const press = await open();
    mocks.safetyReport.mockReturnValue(new Promise(done => { late = done; }));
    await press.selectOptions(screen.getByLabelText('Status'), 'Under review');
    await waitFor(() => expect(mocks.safetyReport).toHaveBeenCalledTimes(2));
    await take(press, 'Close group…', 'Close group');
    expect(await block().findByText('Closed')).toBeInTheDocument();
    await act(async () => late({
      ...DETAIL, report: { ...ABOUT_GROUP, status: 'Under review' }, group: GROUP,
    }));
    expect(screen.getByLabelText('Status')).toHaveValue('Under review');
    expect(block().getByText('Closed')).toBeInTheDocument();
  });

  it.each([
    ['group_message', 'Group message'],
    ['group_name', 'Group name'],
    ['group_photo', 'Group photo'],
  ])('names the context %s', async (context, label) => {
    await open({ report: { ...ABOUT_GROUP, context } });
    expect(screen.getByText('Allegation').nextElementSibling).toHaveTextContent(
      `harassment · Connect · ${label}`);
  });

  it.each([
    ['group_message', 'Group message'],
    ['group_message_edited', 'Group message, as last edited'],
    ['group_name', 'Group name'],
    ['group_photo', 'Group photo'],
    ['shared_trip', 'Shared trip'],
  ])('names the evidence %s and says the server read it', async (kind, label) => {
    mocks.viewEvidence.mockResolvedValue([evidence(kind, '/uploads/x.jpg')]);
    const press = await open({ evidence: [evidence(kind)] });
    expect(screen.getByText(label, { selector: 'li *' })).toBeInTheDocument();
    expect(screen.getByText('Read by the server')).toBeInTheDocument();
    await press.type(screen.getByPlaceholderText(/^Why you need to read/), 'checking a report');
    await press.click(screen.getByRole('button', { name: 'View evidence' }));
    expect(await screen.findByText(/read by the server itself/)).toHaveTextContent(label);
    expect(document.body).not.toHaveTextContent(kind);
    expect(screen.queryByText(/reporter's own copy/)).not.toBeInTheDocument();
  });

  it('does not say that the server read what it could not open', async () => {
    await view(evidence('group_message_unopened', 'GoYo could not open this message.'));
    expect(screen.getByText('Could not be opened', { selector: '.badge' })).toBeInTheDocument();
    expect(screen.getByText(/the server could not open it/)).toHaveTextContent(
      'Group message that could not be opened');
    expect(document.body).not.toHaveTextContent(/read by the server/i);
  });

  it('shows a word it does not know as it came', async () => {
    await open({
      report: { ...ABOUT_GROUP, context: 'group_poll' }, evidence: [evidence('group_poll_text')],
    });
    expect(screen.getByText('Allegation').nextElementSibling).toHaveTextContent(/group_poll$/);
    expect(screen.getByText('group_poll_text')).toBeInTheDocument();
  });

  /** Open the evidence, and only then find it on the page. */
  const view = async (item: SafetyEvidenceItem) => {
    mocks.viewEvidence.mockResolvedValue([item]);
    const press = await open({ evidence: [evidence(item.kind)], group: ERASED });
    expect(screen.queryByRole('img')).not.toBeInTheDocument();
    await press.type(screen.getByPlaceholderText(/^Why you need to read/), 'checking a report');
    await press.click(screen.getByRole('button', { name: 'View evidence' }));
    await screen.findByText(/recorded in the audit log\. Links/);
  };

  it('keeps the lines of a shared trip, as text', async () => {
    const trip = 'Title: <b>Goa</b>\nDay: 1\nSpot: Fort\nand 2 more';
    await view(evidence('shared_trip', trip));
    const shown = screen.getByText(/^Title:/);
    expect(shown.textContent).toBe(trip);
    expect(shown).toHaveStyle({ whiteSpace: 'pre-wrap' });
  });

  it('shows a reported photo, and says so when it no longer loads', async () => {
    await view(evidence('group_photo', PHOTO));
    const photo = screen.getByRole('img', { name: 'Reported group photo' });
    expect(photo).toHaveAttribute('src', `${API_ORIGIN}${PHOTO}`);
    fireEvent.error(photo);
    expect(screen.queryByRole('img')).not.toBeInTheDocument();
    expect(screen.getByText(/no longer loads/)).toBeInTheDocument();
  });

  it('asks nobody else for a photo', async () => {
    await view(evidence('group_photo', 'https://elsewhere.example/x.jpg'));
    expect(screen.queryByRole('img')).not.toBeInTheDocument();
    expect(screen.getByText(/not stored anywhere this panel may load it from/)).toBeInTheDocument();
  });

  it.each([
    ['group_message', null, 'The account this is about has been erased'],
    ['group_name', null, /^Nobody to name/],
    [null, 'ab'.repeat(32), 'No account found for this key'],
  ])('says truly whom it is about: %s, key %s', async (context, reported_key, said) => {
    await open({ report: { ...ABOUT_GROUP, reported_email: null, reported_key, context } });
    expect(screen.getByText(said)).toBeInTheDocument();
    const cannot = screen.getByText(/so no action can be taken/);
    // With neither there is nobody whose reports could be counted.
    expect(screen.queryAllByText('This person, so far')).toHaveLength(reported_key ? 1 : 0);
    if (reported_key) expect(cannot).toHaveTextContent(/linked to this key/);
    else expect(cannot).not.toHaveTextContent(/key/);
  });

  it('does not call unverified in the queue what the server read itself', async () => {
    mocks.safetyReports.mockResolvedValue({
      ...LIST, total: 2,
      items: [{ ...ABOUT_GROUP, evidence_count: 2 }, { ...REPORT, id: 13, evidence_count: 1 }],
    });
    await open();
    expect(screen.getByText('2 from the server')).toBeInTheDocument();
    expect(screen.getByText('1 unverified')).toBeInTheDocument();
  });

  it('does not write of a key in the queue when there is none', async () => {
    mocks.safetyReports.mockResolvedValue({
      ...LIST, items: [{ ...ABOUT_GROUP, reported_email: null, reported_key: null }],
    });
    await open();
    expect(screen.getByText('No account')).toBeInTheDocument();
    expect(screen.queryByText(/^key/)).not.toBeInTheDocument();
  });
});

describe('arriving from the bell', () => {
  const at = (url: string) => render(
    <MemoryRouter initialEntries={[url]}>
      <Link to="/safety?tab=appeals">bell</Link>
      <Safety />
    </MemoryRouter>,
  );
  const tab = (name: string) => screen.getByRole('button', { name });

  it('opens on the queue the link named', () => {
    at('/safety?tab=appeals');
    expect(tab('Appeals')).toHaveClass('active');
  });

  it('moves there when the page is already open', async () => {
    at('/safety');
    expect(tab('Reports')).toHaveClass('active');
    await userEvent.setup().click(screen.getByText('bell'));
    expect(tab('Appeals')).toHaveClass('active');
  });

  it('falls back to reports for a tab it does not have', () => {
    at('/safety?tab=nonsense');
    expect(tab('Reports')).toHaveClass('active');
  });
});
