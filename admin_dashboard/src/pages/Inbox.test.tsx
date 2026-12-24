import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Link, MemoryRouter, Route, Routes, useLocation } from 'react-router-dom';
import { Inbox } from './Inbox';
import { auth } from '../auth';
import type { InboxItem, InboxPage, InboxQuery, PhotoReviewItem } from '../api';
import { PermsContext } from '../components/perms-context';
import { ToastContext } from '../components/toast-context';
import type { AdminPermission } from '../lib/permissions';

const mocks = vi.hoisted(() => ({
  inbox: vi.fn(), supportThread: vi.fn(), updateSupportThread: vi.fn(), supportReply: vi.fn(),
  addGeneralNote: vi.fn(), supportIdentities: vi.fn(), feedbackAssignees: vi.fn(),
  approveReviewedPhoto: vi.fn(), rejectReviewedPhoto: vi.fn(), sendNotice: vi.fn(),
  decideAppeal: vi.fn(), supportFileBlob: vi.fn(), caseDetail: vi.fn(), updateCase: vi.fn(),
  safetyReport: vi.fn(), updateSafetyReport: vi.fn(),
}));
vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const ALL: AdminPermission[] = ['case.view', 'case.manage', 'case.message', 'evidence.view',
  'photo.moderate', 'photo.remove', 'account.restrict'];
const ago = (mins: number) => new Date(Date.now() - mins * 60000).toISOString();

const message = (id: number, title: string, over: Partial<InboxItem> = {}): InboxItem => ({
  kind: 'message', id, title, line: `${title} said something`, status: 'Open', since: ago(40),
  urgent: false, waiting: true, assignee_email: null, unread: 1,
  email: `${title.toLowerCase()}@x.com`, ...over,
});
const heldPhoto = (id: number, place: string): InboxItem => ({
  kind: 'photo', id, title: place, line: '', status: 'Held', since: ago(90), urgent: false,
  waiting: true, assignee_email: null,
  photo: { id, place_id: 1, place_name: place, image_url: '/uploads/x.jpg', created_at: ago(90),
           user_id: 4, pending: true, hidden: false, verdict: 'uncertain', client: null, flags: [],
           scores: null, reports: 0, report_reasons: [] } as unknown as PhotoReviewItem,
});
const page = (items: InboxItem[], over: Partial<InboxPage> = {}): InboxPage => ({
  items, total: items.length, page: 1, page_size: 50, todo: items.length, ...over,
});
const thread = (email: string, over = {}) => ({
  thread: { email, user_name: email.split('@')[0], status: 'Open', assignee_email: null,
            resolved_at: null, updated_at: null, ...over },
  messages: [{ id: 1, sender: 'user', sender_name: null, read: false, text: `Hello from ${email}`,
               created_at: ago(40), files: [{ ref: 'their-file', uploader: 'traveller',
                 content_type: 'image/webp', bytes: 1, width: 1, height: 1, created_at: '', deleted: false }] }],
  notes: [],
});

const toasts = { success: vi.fn(), error: vi.fn() };
function Where() {
  const { pathname, search } = useLocation();
  return <span data-testid="where">{pathname + search}</span>;
}
const renderInbox = (at = '/inbox', { role = 'super_admin' as string | null, permissions = ALL } = {}) => render(
  <PermsContext.Provider value={{ me: null, permissions, role, can: p => permissions.includes(p) }}>
    <ToastContext.Provider value={toasts}>
      <MemoryRouter initialEntries={[at]}>
        <Where />
        <Link to="/inbox/photo/7">photo 7</Link>
        <Link to="/inbox?kind=case" state={{ fresh: true }}>bell</Link>
        <Link to="/users">elsewhere</Link>
        <Routes>
          <Route path="/inbox" element={<Inbox />} />
          <Route path="/inbox/:kind/:id" element={<Inbox />} />
          <Route path="*" element={null} />
        </Routes>
      </MemoryRouter>
    </ToastContext.Provider>
  </PermsContext.Provider>,
);
const list = () => within(screen.getByRole('region', { name: 'Inbox' }));
const pane = () => within(screen.getByRole('region', { name: 'Open item' }));
const where = () => screen.getByTestId('where').textContent;
const rows = () => [...document.querySelectorAll('.inbox-row strong')].map(e => e.textContent);
const openRow = () => document.querySelector('.inbox-row.open strong')?.textContent;
const lastQuery = () => mocks.inbox.mock.lastCall?.[0] as InboxQuery;
/** Past the moment in which a click after a finish is ignored. */
const settle = () => act(() => new Promise(r => setTimeout(r, 650)));

const MIRA = message(1, 'Mira');
const ARUN = message(2, 'Arun');

beforeEach(() => {
  vi.clearAllMocks();
  auth.save({ user_name: 'dana', email: 'dana@goyo.com', role: 'Admin', token: 't' });
  mocks.inbox.mockResolvedValue(page([MIRA, ARUN]));
  mocks.supportThread.mockImplementation((email: string) => Promise.resolve(thread(email)));
  mocks.updateSupportThread.mockImplementation((email: string, patch: object) =>
    Promise.resolve(thread(email, patch).thread));
  mocks.supportReply.mockResolvedValue({ status: 'sent' });
  mocks.addGeneralNote.mockImplementation((_: string, text: string) =>
    Promise.resolve({ id: 9, author_email: 'dana@goyo.com', text, created_at: ago(0) }));
  mocks.supportIdentities.mockResolvedValue([]);
  mocks.feedbackAssignees.mockResolvedValue([{ email: 'dana@goyo.com', user_name: 'dana' }]);
  mocks.approveReviewedPhoto.mockResolvedValue({});
  mocks.rejectReviewedPhoto.mockResolvedValue({});
  mocks.sendNotice.mockResolvedValue({ status: 'sent', recipients: 12 });
});

describe('the list', () => {
  it('opens the first item, in the order the server chose', async () => {
    renderInbox();
    await waitFor(() => expect(where()).toBe('/inbox/message/1'));
    expect(rows()).toEqual(['Mira', 'Arun']);
    expect(openRow()).toBe('Mira');
    expect(await pane().findByText('Hello from mira@x.com')).toBeInTheDocument();
  });

  it('marks what is urgent, whose it is and what has waited a day', async () => {
    mocks.inbox.mockResolvedValue(page([
      message(1, 'Late', { since: ago(1500), urgent: true, assignee_email: 'dana@goyo.com' }),
      message(2, 'Answered', { since: ago(3000), waiting: false }),
    ]));
    renderInbox();
    const late = (await list().findByText('Late')).closest('button')!;
    expect(within(late).getByText('Urgent')).toBeInTheDocument();
    expect(within(late).getByText('dana')).toBeInTheDocument();
    expect(within(late).getByText('1d')).toHaveClass('late');
    // Nobody is waiting on this one, so its age is not a wait.
    const done = list().getByText('Answered').closest('button')!;
    expect(within(done).getByText('2d')).not.toHaveClass('late');
  });

  it('asks for what the address says, and ignores what it does not know', async () => {
    renderInbox('/inbox?view=reports&state=done&kind=case');
    await waitFor(() => expect(lastQuery()).toMatchObject({ view: 'reports', state: 'done', kind: 'case' }));
    renderInbox('/inbox?view=nonsense&kind=nonsense');
    await waitFor(() => expect(lastQuery()).toMatchObject({ view: 'todo', state: 'open', kind: undefined }));
  });

  it('looks again when the open tab is pressed, and never empties for good', async () => {
    const press = userEvent.setup();
    renderInbox();
    await list().findByText('Arun');
    const asked = mocks.inbox.mock.calls.length;
    await press.click(screen.getByRole('button', { name: /^To do/ }));
    expect(rows()).toEqual(['Mira', 'Arun']);
    expect(mocks.inbox.mock.calls.length).toBeGreaterThan(asked);
  });

  it('drops an old search when a bell link is followed', async () => {
    const press = userEvent.setup();
    renderInbox();
    await press.type(await screen.findByLabelText('Search the inbox'), 'mira');
    await waitFor(() => expect(lastQuery().q).toBe('mira'));
    await press.click(screen.getByText('bell'));
    await waitFor(() => expect(lastQuery()).toMatchObject({ kind: 'case', q: '' }));
    expect(screen.getByLabelText('Search the inbox')).toHaveValue('');
  });

  it('says what it is narrowed to, and widens again', async () => {
    const press = userEvent.setup();
    renderInbox('/inbox?kind=case');
    expect(await screen.findByText(/only photo reports/i)).toBeInTheDocument();
    await press.click(screen.getByRole('button', { name: 'Show every kind' }));
    await waitFor(() => expect(lastQuery().kind).toBeUndefined());
  });

  it('never says all done when it could not ask', async () => {
    mocks.inbox.mockRejectedValue(new Error('down'));
    renderInbox();
    expect(await list().findByRole('button', { name: /try again|retry/i })).toBeInTheDocument();
    expect(screen.queryByText(/all done/i)).toBeNull();
    // It has stopped trying for now, so nothing should look busy.
    expect(document.querySelector('.inbox-items .spinner')).toBeNull();
  });

  it('says all done when it is', async () => {
    mocks.inbox.mockResolvedValue(page([]));
    renderInbox();
    expect(await screen.findByText(/all done/i)).toBeInTheDocument();
  });

  it('hides held photos from a role that cannot decide them', async () => {
    renderInbox('/inbox', { role: 'support_agent' });
    await list().findByText('Mira');
    expect(screen.queryByRole('button', { name: 'Photos' })).toBeNull();
    await userEvent.setup().click(screen.getByRole('button', { name: 'More' }));
    expect(screen.queryByRole('button', { name: /safety records/i })).toBeNull();
    expect(screen.getByRole('button', { name: /all photo cases/i })).toBeInTheDocument();
  });
});

describe('finishing an item', () => {
  it('resolves it, opens the next, and can reopen it', async () => {
    const press = userEvent.setup();
    renderInbox();
    await pane().findByText('Hello from mira@x.com');
    mocks.inbox.mockResolvedValue(page([ARUN]));
    await press.click(pane().getByRole('button', { name: 'Resolve' }));

    expect(mocks.updateSupportThread).toHaveBeenCalledWith('mira@x.com', { status: 'Resolved', read_to: 1 });
    await waitFor(() => expect(where()).toBe('/inbox/message/2'));
    expect(rows()).toEqual(['Arun']);
    expect(screen.getByRole('status')).toHaveTextContent('Mira is resolved');

    await press.click(screen.getByRole('button', { name: 'Reopen' }));
    expect(mocks.updateSupportThread).toHaveBeenLastCalledWith('mira@x.com', { status: 'Open' });
    await waitFor(() => expect(where()).toBe('/inbox/message/1'));
  });

  it('leaves the admin where they are when the answer is slow', async () => {
    let land: (v: unknown) => void = () => {};
    mocks.updateSupportThread.mockReturnValue(new Promise(r => { land = r; }));
    const third = message(3, 'Devi');
    mocks.inbox.mockResolvedValue(page([MIRA, ARUN, third]));
    renderInbox();
    await pane().findByText('Hello from mira@x.com');
    fireEvent.click(pane().getByRole('button', { name: 'Resolve' }));
    fireEvent.click(list().getByText('Devi'));
    await pane().findByText('Hello from devi@x.com');
    mocks.inbox.mockResolvedValue(page([ARUN, third]));
    await act(async () => land(thread('mira@x.com', { status: 'Resolved' }).thread));
    expect(where()).toBe('/inbox/message/3');
    expect(rows()).toEqual(['Arun', 'Devi']);
  });

  it('does not call them back to the Inbox from another page', async () => {
    let land: (v: unknown) => void = () => {};
    mocks.updateSupportThread.mockReturnValue(new Promise(r => { land = r; }));
    renderInbox();
    await pane().findByText('Hello from mira@x.com');
    fireEvent.click(pane().getByRole('button', { name: 'Resolve' }));
    fireEvent.click(screen.getByText('elsewhere'));
    await act(async () => land(thread('mira@x.com', { status: 'Resolved' }).thread));
    expect(where()).toBe('/users');
  });

  it('is out of the list at once, however slow the next answer', async () => {
    renderInbox();
    await pane().findByText('Hello from mira@x.com');
    mocks.inbox.mockReturnValue(new Promise(() => {}));
    fireEvent.click(pane().getByRole('button', { name: 'Resolve' }));
    await waitFor(() => expect(where()).toBe('/inbox/message/2'));
    expect(rows()).toEqual(['Arun']);
  });

  it('says so when it could not be reopened', async () => {
    const press = userEvent.setup();
    renderInbox();
    await pane().findByText('Hello from mira@x.com');
    await press.click(pane().getByRole('button', { name: 'Resolve' }));
    mocks.updateSupportThread.mockRejectedValue(new Error('no'));
    await press.click(await screen.findByRole('button', { name: 'Reopen' }));
    await waitFor(() => expect(toasts.error).toHaveBeenCalled());
  });

  it('ignores a second click meant for the item that has just gone', async () => {
    renderInbox();
    await pane().findByText('Hello from mira@x.com');
    fireEvent.click(pane().getByRole('button', { name: 'Resolve' }));
    await pane().findByText('Hello from arun@x.com');
    fireEvent.click(pane().getByRole('button', { name: 'Resolve' }));
    expect(mocks.updateSupportThread).toHaveBeenCalledTimes(1);
    await settle();
    fireEvent.click(pane().getByRole('button', { name: 'Resolve' }));
    expect(mocks.updateSupportThread).toHaveBeenCalledTimes(2);
  });

  it('sends and resolves, and does not resolve what was not sent', async () => {
    const press = userEvent.setup();
    renderInbox();
    await press.type(await pane().findByLabelText('Reply'), 'All sorted.');
    mocks.supportReply.mockRejectedValueOnce(new Error('no'));
    await press.click(pane().getByRole('button', { name: 'Send and resolve' }));
    await waitFor(() => expect(toasts.error).toHaveBeenCalled());
    expect(mocks.updateSupportThread).not.toHaveBeenCalled();
    expect(pane().getByLabelText('Reply')).toHaveValue('All sorted.');

    await press.click(pane().getByRole('button', { name: 'Send and resolve' }));
    expect(mocks.supportReply).toHaveBeenLastCalledWith('mira@x.com', { text: 'All sorted.' });
    await waitFor(() => expect(mocks.updateSupportThread)
      .toHaveBeenCalledWith('mira@x.com', { status: 'Resolved', read_to: 1 }));
  });

  it('keeps an answered message open when it leaves the list', async () => {
    const press = userEvent.setup();
    renderInbox();
    await press.type(await pane().findByLabelText('Reply'), 'Looking now.');
    mocks.inbox.mockResolvedValue(page([ARUN]));
    await press.click(pane().getByRole('button', { name: 'Send' }));
    await waitFor(() => expect(rows()).toEqual(['Arun']));
    expect(where()).toBe('/inbox/message/1');
    expect(pane().getByText('Hello from mira@x.com')).toBeInTheDocument();
  });

  it('stops saying somebody waits once they are answered', async () => {
    const press = userEvent.setup();
    renderInbox();
    expect(await pane().findByText('Waiting 40m')).toBeInTheDocument();
    const answered = thread('mira@x.com');
    answered.messages[0].read = true;
    mocks.supportThread.mockResolvedValue(answered);
    await press.type(pane().getByLabelText('Reply'), 'Done.');
    await press.click(pane().getByRole('button', { name: 'Send' }));
    await waitFor(() => expect(pane().queryByText(/^Waiting/)).toBeNull());
    expect(pane().getByText('Open')).toBeInTheDocument();
  });

  it('approves a held photo with one click and asks before rejecting', async () => {
    const press = userEvent.setup();
    mocks.inbox.mockResolvedValue(page([heldPhoto(7, 'Marari'), heldPhoto(8, 'Munnar')]));
    renderInbox('/inbox?view=photos');
    await press.click(await pane().findByRole('button', { name: 'Reject' }));
    expect(mocks.rejectReviewedPhoto).not.toHaveBeenCalled();
    mocks.inbox.mockResolvedValue(page([heldPhoto(8, 'Munnar')]));
    await press.click(screen.getByRole('button', { name: 'Reject and delete' }));
    expect(mocks.rejectReviewedPhoto).toHaveBeenCalledWith(7);
    await waitFor(() => expect(where()).toBe('/inbox/photo/8?view=photos'));
    // It is gone for good, so nothing offers to bring it back.
    expect(screen.queryByRole('button', { name: /reopen|go back/i })).toBeNull();
    // Nor does going back to its address offer the decision again.
    await press.click(screen.getByText('photo 7'));
    expect(await pane().findByText(/no longer waiting here/i)).toBeInTheDocument();
    await press.click(list().getByText('Munnar'));
    await settle();
    await press.click(pane().getByRole('button', { name: 'Approve' }));
    expect(mocks.approveReviewedPhoto).toHaveBeenCalledWith(8);
  });
});

describe('a report', () => {
  const aCase = (status: string) => ({
    case: { id: 5, case_ref: 'GY-AAAAAA', label: 'GY-AAAAAA', category_label: 'Spam', status,
            solved: status === 'Resolved', priority: 'Normal', assignee_email: null, sensitive: false,
            created_at: ago(50), updated_at: ago(50), description: null, duplicate_of: null },
    photo: null, place: { id: 1, name: 'Blue Lagoon', status: 'approved' }, reporter: null, owner: null,
    evidence: [], conversations: { reporter: null, owner: null }, events: [], notes: [], actions: [],
    duplicates: [], related: [],
  });
  const CASE: InboxItem = { ...message(5, 'Blue Lagoon'), kind: 'case', ref: 'GY-AAAAAA', email: undefined };
  const REPORT: InboxItem = { ...message(3, 'harassment'), kind: 'report', line: 'connect', email: undefined };

  it('moves on when its case is solved, and not when it is only changed', async () => {
    const press = userEvent.setup();
    mocks.inbox.mockResolvedValue(page([CASE, ARUN]));
    mocks.caseDetail.mockResolvedValue(aCase('New'));
    mocks.updateCase.mockResolvedValueOnce(aCase('New')).mockResolvedValueOnce(aCase('Resolved'));
    renderInbox();
    await press.click(await pane().findByRole('button', { name: 'Assign to me' }));
    expect(mocks.updateCase).toHaveBeenLastCalledWith(5, { assignee_email: 'dana@goyo.com' });
    expect(where()).toBe('/inbox/case/5');
    await press.click(pane().getByRole('button', { name: 'Resolve' }));
    expect(mocks.updateCase).toHaveBeenLastCalledWith(5, { status: 'Resolved' });
    await waitFor(() => expect(where()).toBe('/inbox/message/2'));
    expect(screen.getByRole('status')).toHaveTextContent('GY-AAAAAA is resolved');
  });

  it('loads the next case though a change to the last one is still out', async () => {
    const other: InboxItem = { ...CASE, id: 6, title: 'Fort Kochi', ref: 'GY-BBBBBB' };
    const second = aCase('New');
    second.case = { ...second.case, id: 6, case_ref: 'GY-BBBBBB' };
    let change: (v: unknown) => void = () => {};
    let open: (v: unknown) => void = () => {};
    mocks.inbox.mockResolvedValue(page([CASE, other]));
    mocks.caseDetail.mockImplementation((id: number) =>
      (id === 5 ? Promise.resolve(aCase('New')) : new Promise(r => { open = r; })));
    mocks.updateCase.mockReturnValue(new Promise(r => { change = r; }));
    renderInbox();
    fireEvent.click(await pane().findByRole('button', { name: 'Assign to me' }));
    fireEvent.click(list().getByText('Fort Kochi'));
    await act(async () => change(aCase('New')));
    await act(async () => open(second));
    expect(pane().getByText('GY-BBBBBB')).toBeInTheDocument();
  });

  it('keeps an unsent reply to each side of a case while others are read', async () => {
    const press = userEvent.setup();
    mocks.inbox.mockResolvedValue(page([CASE, ARUN]));
    mocks.caseDetail.mockResolvedValue(aCase('New'));
    renderInbox();
    await press.type(await pane().findByLabelText('Message to the reporter'), 'To the reporter');
    await press.click(pane().getByRole('button', { name: "Photo's owner" }));
    expect(pane().getByLabelText("Message to the photo's owner")).toHaveValue('');
    await press.type(pane().getByLabelText("Message to the photo's owner"), 'To the owner');
    await press.click(list().getByText('Arun'));
    await pane().findByText('Hello from arun@x.com');
    await press.click(list().getByText('Blue Lagoon'));
    expect(await pane().findByLabelText('Message to the reporter')).toHaveValue('To the reporter');
    await press.click(pane().getByRole('button', { name: "Photo's owner" }));
    expect(pane().getByLabelText("Message to the photo's owner")).toHaveValue('To the owner');
  });

  it('opens a case from its address alone, though no list shows it', async () => {
    mocks.caseDetail.mockResolvedValue(aCase('Resolved'));
    renderInbox('/inbox/case/5');
    expect(await pane().findByText('GY-AAAAAA')).toBeInTheDocument();
    expect(where()).toBe('/inbox/case/5');
  });

  it('moves on when a report about a person is dismissed', async () => {
    const press = userEvent.setup();
    const report = (status: string) => ({
      report: { id: 3, created_at: ago(9), source: 'connect', reason: 'harassment', context: null, status,
                assigned_to: null, reporter: 'm***@x.com', reported_email: 'arun@x.com', reported_key: null,
                group_id: null, evidence_count: 0, evidence_verified: false, note: null, captured_at: ago(9),
                resolution: null, resolved_at: null },
      evidence: [], group: null,
      subject: { reports_total: 1, distinct_reporters_30d: 1, distinct_reporters_90d: 1,
                 verified_evidence: 0, signals: {}, actions: [], open_appeals: 0 },
    });
    mocks.inbox.mockResolvedValue(page([REPORT, ARUN]));
    mocks.safetyReport.mockResolvedValueOnce(report('Open')).mockResolvedValue(report('Dismissed'));
    mocks.updateSafetyReport.mockResolvedValue({});
    renderInbox();
    await press.selectOptions(await pane().findByLabelText('Status'), 'Dismissed');
    await waitFor(() => expect(where()).toBe('/inbox/message/2'));
    expect(mocks.updateSafetyReport).toHaveBeenCalledWith(3, { status: 'Dismissed' });
  });

  it('moves on once an appeal is decided, and never offers it again', async () => {
    const press = userEvent.setup();
    mocks.decideAppeal.mockResolvedValue({ status: 'Upheld' });
    mocks.inbox.mockResolvedValue(page([{
      ...message(6, 'Arun'), kind: 'appeal', email: undefined,
      appeal: { id: 6, user_email: 'arun@x.com', text: 'Please look again', status: 'Open', created_at: ago(9),
                decided_by: null, decided_at: null, decision_note: null, action: null },
    }, MIRA]));
    renderInbox();
    // The person reads the reason, so there has to be one.
    expect(await pane().findByRole('button', { name: 'Uphold' })).toBeDisabled();
    await press.type(pane().getByRole('textbox'), 'The photo was not yours.');
    await press.click(pane().getByRole('button', { name: 'Uphold' }));
    await press.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Uphold' }));
    expect(mocks.decideAppeal).toHaveBeenCalledWith(6,
      { status: 'Upheld', decision_note: 'The photo was not yours.' });
    await waitFor(() => expect(where()).toBe('/inbox/message/1'));
    expect(screen.getByRole('status')).toHaveTextContent('Appeal decided');
    expect(screen.queryByRole('button', { name: /go back|reopen/i })).toBeNull();
  });
});

describe('a message', () => {
  it('keeps each unsent reply with its own traveller', async () => {
    const press = userEvent.setup();
    renderInbox();
    await press.type(await pane().findByLabelText('Reply'), 'For Mira');
    await press.click(list().getByText('Arun'));
    await pane().findByText('Hello from arun@x.com');
    expect(pane().getByLabelText('Reply')).toHaveValue('');
    await press.type(pane().getByLabelText('Reply'), 'For Arun');
    await press.click(list().getByText('Mira'));
    await pane().findByText('Hello from mira@x.com');
    expect(pane().getByLabelText('Reply')).toHaveValue('For Mira');
  });

  it('can be read and left resolved when they write again', async () => {
    const press = userEvent.setup();
    mocks.supportThread.mockImplementation((email: string) =>
      Promise.resolve(thread(email, { status: 'Resolved' })));
    renderInbox();
    await press.click(await pane().findByRole('button', { name: 'Mark as read' }));
    expect(mocks.updateSupportThread)
      .toHaveBeenCalledWith('mira@x.com', { status: 'Resolved', read_to: 1 });
    await waitFor(() => expect(where()).toBe('/inbox/message/2'));
  });

  it('cannot be sent twice by leaving and coming back before the answer', async () => {
    const press = userEvent.setup();
    let land: (v: unknown) => void = () => {};
    mocks.supportReply.mockReturnValue(new Promise(r => { land = r; }));
    renderInbox();
    await press.type(await pane().findByLabelText('Reply'), 'Once only');
    await press.click(pane().getByRole('button', { name: 'Send' }));
    await press.click(list().getByText('Arun'));
    await pane().findByText('Hello from arun@x.com');
    await press.click(list().getByText('Mira'));
    await pane().findByText('Hello from mira@x.com');
    expect(pane().getByRole('button', { name: /sending/i })).toBeDisabled();
    await act(async () => land({ status: 'sent' }));
    expect(pane().getByLabelText('Reply')).toHaveValue('');
    expect(mocks.supportReply).toHaveBeenCalledTimes(1);
  });

  it('never fetches their picture before it is asked for', async () => {
    renderInbox();
    expect(await pane().findByRole('button', { name: /show photo/i })).toBeInTheDocument();
    expect(mocks.supportFileBlob).not.toHaveBeenCalled();
  });

  it('shows a note among the messages, for admins', async () => {
    const press = userEvent.setup();
    renderInbox();
    await press.click(await pane().findByRole('button', { name: 'Note' }));
    await press.type(pane().getByLabelText('Internal note'), 'Third time this week');
    await press.click(pane().getByRole('button', { name: /add note/i }));
    expect(mocks.addGeneralNote).toHaveBeenCalledWith('mira@x.com', 'Third time this week');
    expect((await pane().findByText('Third time this week')).closest('[data-kind]'))
      .toHaveAttribute('data-kind', 'note');
    expect(mocks.supportReply).not.toHaveBeenCalled();
  });

  it('offers a Read-only admin nothing they cannot do', async () => {
    renderInbox('/inbox', { role: 'read_only', permissions: ['case.view'] });
    await pane().findByText('Hello from mira@x.com');
    expect(pane().getByText(/may read this conversation but not write/i)).toBeInTheDocument();
    expect(pane().queryByRole('button', { name: 'Resolve' })).toBeNull();
    expect(pane().queryByRole('textbox')).toBeNull();
  });
});

describe('the keys', () => {
  const key = (k: string, on: Element = document.body) => fireEvent.keyDown(on, { key: k });

  it('move through the list and work the open item', async () => {
    renderInbox();
    await pane().findByText('Hello from mira@x.com');
    key('j');
    await waitFor(() => expect(where()).toBe('/inbox/message/2'));
    key('j');                                              // the last one
    expect(where()).toBe('/inbox/message/2');
    key('k');
    await waitFor(() => expect(where()).toBe('/inbox/message/1'));
    await pane().findByText('Hello from mira@x.com');
    key('n');
    expect(pane().getByLabelText('Internal note')).toHaveFocus();
    act(() => (document.activeElement as HTMLElement).blur());
    key('e');
    expect(mocks.updateSupportThread).toHaveBeenCalledWith('mira@x.com', { status: 'Resolved', read_to: 1 });
  });

  it('are only letters while somebody is typing or a dialog is open', async () => {
    renderInbox();
    const box = await pane().findByLabelText('Reply');
    key('e', box);
    key('j', box);
    fireEvent.keyDown(document.body, { key: 'e', ctrlKey: true });
    key('?');
    expect(screen.getByRole('dialog', { name: 'Keyboard shortcuts' })).toBeInTheDocument();
    key('e');
    key('j');
    expect(mocks.updateSupportThread).not.toHaveBeenCalled();
    expect(where()).toBe('/inbox/message/1');
  });
});

describe('a notice', () => {
  const openNotice = async (press: ReturnType<typeof userEvent.setup>) => {
    await press.click(screen.getByRole('button', { name: 'More' }));
    await press.click(screen.getByRole('button', { name: 'Send a notice' }));
  };

  it('asks before it goes to everyone', async () => {
    const press = userEvent.setup();
    renderInbox();
    await openNotice(press);
    await press.type(screen.getByLabelText('Title'), 'Maintenance');
    await press.click(screen.getByRole('button', { name: 'Send\u2026' }));
    expect(screen.getByText(/EVERY traveller/)).toBeInTheDocument();
    expect(mocks.sendNotice).not.toHaveBeenCalled();
    await press.click(screen.getByRole('button', { name: 'Send to everyone' }));
    expect(mocks.sendNotice).toHaveBeenCalledExactlyOnceWith('Maintenance', '', '');
  });

  // Null is before /me has answered: it must not appear and be taken away.
  it.each(['moderator', 'support_agent', 'read_only', null])('is not offered to %s', async role => {
    const press = userEvent.setup();
    renderInbox('/inbox', { role });
    await press.click(screen.getByRole('button', { name: 'More' }));
    expect(screen.queryByRole('button', { name: 'Send a notice' })).toBeNull();
  });
});
