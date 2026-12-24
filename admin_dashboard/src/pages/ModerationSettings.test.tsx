import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { ModerationSettings } from './ModerationSettings';
import type { ReportCategory, SupportIdentity } from '../api';
import { PermsContext } from '../components/perms-context';
import type { PermsApi } from '../components/perms-context';
import { ToastContext } from '../components/toast-context';
import type { AdminPermission } from '../lib/permissions';

const mocks = vi.hoisted(() => ({
  savedReplies: vi.fn(),
  addSavedReply: vi.fn(),
  updateSavedReply: vi.fn(),
  deleteSavedReply: vi.fn(),
  reportCategories: vi.fn(),
  addReportCategory: vi.fn(),
  updateReportCategory: vi.fn(),
  supportIdentities: vi.fn(),
  addSupportIdentity: vi.fn(),
  updateSupportIdentity: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  // strictApi, not a spread of the real `api`: a method this file forgets to
  // stub has to fail here rather than quietly reach localhost:8000.
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const category = (
  over: Partial<ReportCategory> & { key: string; label: string },
): ReportCategory => ({
  enabled: true,
  hides_photo: false,
  default_priority: 'Normal',
  sort_order: 1,
  seeded: false,
  created_at: '2026-12-01T09:00:00',
  updated_at: null,
  ...over,
});

const EXPLICIT = category({
  key: 'explicit', label: 'Pornography or explicit content',
  hides_photo: true, default_priority: 'Urgent', seeded: true, sort_order: 1,
});
const QUALITY = category({
  key: 'poor_quality', label: 'Poor image quality', seeded: true, sort_order: 2,
});

const identity = (
  over: Partial<SupportIdentity> & { key: string; display_name: string },
): SupportIdentity => ({
  enabled: true,
  is_default: false,
  sort_order: 1,
  seeded: false,
  created_at: '2026-12-01T09:00:00',
  updated_at: null,
  ...over,
});

const SUPPORT = identity({
  key: 'goyo_support', display_name: 'GoYo Chat Support',
  is_default: true, seeded: true, sort_order: 1,
});
const SAFETY = identity({ key: 'goyo_safety', display_name: 'GoYo Safety', sort_order: 2 });
const RETIRED = identity({
  key: 'goyo_help', display_name: 'GoYo Help', enabled: false, sort_order: 3,
});

/** A Super Admin: `settings.moderation` is the only role that holds it. */
const WRITER: AdminPermission[] = [
  'case.view', 'case.manage', 'case.message', 'settings.moderation',
];
/**
 * A Moderator. They can READ both lists -- the two GETs are behind
 * `case.view` and `_CASEWORK` lets them through -- and change nothing,
 * because every write is behind `settings.moderation`. That asymmetry is
 * what the gating test below is about.
 */
const READER: AdminPermission[] = [
  'case.view', 'case.manage', 'case.message', 'photo.moderate',
];

const REFUSAL = 'Your admin role may read these lists but not change them.';

const renderPage = (over: { permissions?: AdminPermission[] } = {}) => {
  const permissions = over.permissions ?? WRITER;
  const toasts = { success: vi.fn(), error: vi.fn() };
  const perms: PermsApi = {
    me: null,
    permissions,
    can: perm => permissions.includes(perm),
    role: null,
  };
  const view = render(
    <PermsContext.Provider value={perms}>
      <ToastContext.Provider value={toasts}>
        <ModerationSettings />
      </ToastContext.Provider>
    </PermsContext.Provider>,
  );
  return { ...view, toasts };
};

/** An axios failure as the response interceptor hands it on. */
const refusal = (status: number, detail: string) => Object.assign(
  new Error(`Request failed with status code ${status}`),
  { isAxiosError: true, response: { status, data: { detail } } },
);

/** A promise the test settles by hand, to catch a row mid-write. */
function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>(r => { resolve = r; });
  return { promise, resolve };
}

beforeEach(() => {
  mocks.savedReplies.mockResolvedValue([
    { id: 1, title: 'Date of birth', text: 'Hi {name}, what is the right date?', sort_order: 1 },
  ]);
  mocks.reportCategories.mockResolvedValue([EXPLICIT, QUALITY]);
  mocks.supportIdentities.mockResolvedValue([SUPPORT, SAFETY, RETIRED]);
});

describe('the two lists', () => {
  it('renders every reason and every sender the server named', async () => {
    renderPage();

    expect(await screen.findByDisplayValue('Pornography or explicit content')).toBeInTheDocument();
    expect(screen.getByDisplayValue('Poor image quality')).toBeInTheDocument();
    expect(screen.getByText('explicit')).toBeInTheDocument();
    expect(screen.getByText('poor_quality')).toBeInTheDocument();
    // What each reason does, not only its name: the hold on the photo and the
    // priority a case opens at are the whole reason this screen exists.
    expect(screen.getByRole('checkbox', { name: 'Hides the photo for explicit' })).toBeChecked();
    expect(screen.getByRole('checkbox', { name: 'Hides the photo for poor_quality' }))
      .not.toBeChecked();
    expect(screen.getByRole('combobox', { name: 'Default priority for explicit' }))
      .toHaveDisplayValue('Urgent');
    expect(screen.getByRole('checkbox', { name: 'Offer poor_quality to travellers' }))
      .toBeChecked();

    expect(await screen.findByDisplayValue('GoYo Chat Support')).toBeInTheDocument();
    expect(screen.getByDisplayValue('GoYo Safety')).toBeInTheDocument();
    expect(screen.getByDisplayValue('GoYo Help')).toBeInTheDocument();
    expect(screen.getByRole('checkbox', { name: 'Offer goyo_help to admins' })).not.toBeChecked();
  });
});

describe('adding', () => {
  it('posts the label typed for a new reason, and shows the row the server made', async () => {
    const press = userEvent.setup();
    const made = category({ key: 'blurry_edges', label: 'Blurry edges', sort_order: 3 });
    mocks.addReportCategory.mockResolvedValue(made);
    renderPage();
    await screen.findByDisplayValue('Poor image quality');

    await press.type(screen.getByLabelText('A new reason'), 'Blurry edges');
    await press.click(screen.getByRole('button', { name: 'Add reason' }));

    await waitFor(() => expect(mocks.addReportCategory).toHaveBeenCalledWith({
      label: 'Blurry edges', hides_photo: false, default_priority: 'Normal',
    }));
    // The key came back from the server, which is the only place it is ever
    // made; the page never guesses one.
    expect(await screen.findByText('blurry_edges')).toBeInTheDocument();
    expect(screen.getByLabelText('A new reason')).toHaveValue('');
  });

  it('posts a new sender as a display name and nothing else', async () => {
    const press = userEvent.setup();
    mocks.addSupportIdentity.mockResolvedValue(
      identity({ key: 'goyo_trust', display_name: 'GoYo Trust', sort_order: 4 }),
    );
    renderPage();
    await screen.findByDisplayValue('GoYo Chat Support');

    await press.type(screen.getByLabelText('A new sender name'), 'GoYo Trust');
    await press.click(screen.getByRole('button', { name: 'Add sender' }));

    // The route's body is `{display_name}` alone: a new sender starts
    // switched on and is never the default, so there is nothing else to send.
    await waitFor(() => expect(mocks.addSupportIdentity).toHaveBeenCalledWith('GoYo Trust'));
    expect(await screen.findByText('goyo_trust')).toBeInTheDocument();
  });
});

describe('changing a reason', () => {
  it('patches only `enabled` when it is switched off', async () => {
    const press = userEvent.setup();
    mocks.updateReportCategory.mockResolvedValue({ ...QUALITY, enabled: false });
    renderPage();
    await screen.findByDisplayValue('Poor image quality');

    await press.click(screen.getByRole('checkbox', { name: 'Offer poor_quality to travellers' }));

    // The body, not just the call: a page that sends the whole row back would
    // re-send a label an admin is halfway through typing, and would relabel a
    // category from a stale copy of it.
    await waitFor(() => expect(mocks.updateReportCategory)
      .toHaveBeenCalledWith('poor_quality', { enabled: false }));
    expect(await screen.findByRole('checkbox', { name: 'Offer poor_quality to travellers' }))
      .not.toBeChecked();
  });

  it('patches only `default_priority`, and offers only the priorities the server knows', async () => {
    const press = userEvent.setup();
    mocks.updateReportCategory.mockResolvedValue({ ...QUALITY, default_priority: 'High' });
    renderPage();
    await screen.findByDisplayValue('Poor image quality');

    const picker = screen.getByRole('combobox', { name: 'Default priority for poor_quality' });
    // Anything outside CASE_PRIORITIES is a 400 from the route. The page does
    // not re-check the value -- it simply cannot offer one the server would
    // refuse, which is the honest way round.
    expect(picker).toHaveDisplayValue('Normal');
    expect(Array.from(picker.querySelectorAll('option')).map(o => o.textContent))
      .toEqual(['Low', 'Normal', 'High', 'Urgent']);

    await press.selectOptions(picker, 'High');

    await waitFor(() => expect(mocks.updateReportCategory)
      .toHaveBeenCalledWith('poor_quality', { default_priority: 'High' }));
    expect(await screen.findByRole('combobox', { name: 'Default priority for poor_quality' }))
      .toHaveDisplayValue('High');
  });

  /**
   * Each row locks on its OWN write. `busy` used to hold a single key, and
   * only the row being written is disabled -- so a second row stayed clickable,
   * and the first answer's `finally` then cleared the lock belonging to the
   * second, re-enabling a row whose own PATCH was still out. A further click
   * there sent a value read off the row as it was before its answer, and
   * whichever landed last won -- so the checkbox could settle on the opposite
   * of what was clicked last.
   */
  it('keeps a row locked while its own write is still out', async () => {
    const press = userEvent.setup();
    const slow = deferred<ReportCategory>();
    mocks.updateReportCategory
      // The SECOND row answers first, which is the ordering that broke it.
      .mockReturnValueOnce(slow.promise)
      .mockResolvedValueOnce({ ...QUALITY, hides_photo: true });
    renderPage();
    await screen.findByDisplayValue('Poor image quality');

    const first = () => screen.getByRole('checkbox', { name: 'Hides the photo for explicit' });
    const second = () => screen.getByRole('checkbox', { name: 'Hides the photo for poor_quality' });

    await press.click(first());
    // Locked, and its neighbour deliberately is not: two admins' worth of
    // rows on one screen should not wait on each other.
    await waitFor(() => expect(first()).toBeDisabled());
    expect(second()).toBeEnabled();

    await press.click(second());
    await waitFor(() => expect(second()).toBeEnabled());
    // The point: the first row's write has not answered, so it is still locked.
    expect(first()).toBeDisabled();

    slow.resolve({ ...EXPLICIT, hides_photo: false });
    await waitFor(() => expect(first()).toBeEnabled());
  });

  it('patches only `label` when one of the six seeded reasons is relabelled', async () => {
    const press = userEvent.setup();
    mocks.updateReportCategory.mockResolvedValue({ ...QUALITY, label: 'Blurry or dark' });
    renderPage();
    const box = await screen.findByDisplayValue('Poor image quality');

    await press.clear(box);
    await press.type(box, 'Blurry or dark');
    await press.click(screen.getByRole('button', { name: 'Save the label for poor_quality' }));

    // Relabelling a seeded category is supported; renaming its key is not,
    // and the body shows the page never tries.
    await waitFor(() => expect(mocks.updateReportCategory)
      .toHaveBeenCalledWith('poor_quality', { label: 'Blurry or dark' }));
  });
});

/**
 * The central gating test. Reading is `case.view`, which a Moderator and a
 * Support Agent both hold; every write is `settings.moderation`, which only a
 * Super Admin holds. A page that rendered the controls anyway would be
 * offering changes the route can only answer with 403, and a page that
 * rendered nothing would hide lists they are entitled to read.
 */
describe('without settings.moderation', () => {
  it('shows both lists, says why there are no controls, and renders none', async () => {
    renderPage({ permissions: READER });

    expect(await screen.findByText('Pornography or explicit content')).toBeInTheDocument();
    expect(screen.getByText('Poor image quality')).toBeInTheDocument();
    expect(screen.getByText('explicit')).toBeInTheDocument();
    expect(await screen.findByText('GoYo Chat Support')).toBeInTheDocument();
    expect(screen.getByText('GoYo Safety')).toBeInTheDocument();

    expect(screen.getByText(REFUSAL)).toBeInTheDocument();

    // Not empty controls, and not a blank page: no controls at all.
    expect(screen.queryAllByRole('textbox')).toHaveLength(0);
    expect(screen.queryAllByRole('checkbox')).toHaveLength(0);
    expect(screen.queryAllByRole('radio')).toHaveLength(0);
    expect(screen.queryAllByRole('combobox')).toHaveLength(0);
    expect(screen.queryByRole('button', { name: 'Add reason' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Add sender' })).not.toBeInTheDocument();
  });

  it('says nothing about the refusal to a Super Admin', async () => {
    renderPage();
    await screen.findByDisplayValue('Poor image quality');

    expect(screen.queryByText(REFUSAL)).not.toBeInTheDocument();
  });
});

describe('the generated key', () => {
  it('is shown and is editable nowhere', async () => {
    renderPage();
    await screen.findByDisplayValue('Poor image quality');

    // Every report row stores the category's key as its `reason`, and every
    // message stores its sender's, so a key is made once and never changes.
    for (const key of ['explicit', 'poor_quality', 'goyo_support', 'goyo_safety']) {
      expect(screen.getByText(key)).toBeInTheDocument();
      expect(screen.queryByDisplayValue(key)).not.toBeInTheDocument();
    }
    // Belt and braces: no box anywhere holds a key, however it is labelled.
    const held = screen.getAllByRole('textbox').map(box => (box as HTMLInputElement).value);
    expect(held).not.toContain('explicit');
    expect(held).not.toContain('goyo_support');
  });
});

describe('a sender name another sender already uses', () => {
  it('is toasted in the server\'s words, and the row is left as the server has it', async () => {
    const press = userEvent.setup();
    const detail = 'Another sender already uses that name';
    mocks.updateSupportIdentity.mockRejectedValue(refusal(409, detail));
    const { toasts } = renderPage();
    const box = await screen.findByDisplayValue('GoYo Safety');

    await press.clear(box);
    await press.type(box, 'GoYo Chat Support');
    await press.click(screen.getByRole('button', { name: 'Save the name for goyo_safety' }));

    await waitFor(() => expect(toasts.error).toHaveBeenCalledWith(detail));
    // Nothing optimistic: the row reads what the server still holds, rather
    // than showing a rename that did not happen.
    expect(await screen.findByDisplayValue('GoYo Safety')).toBeInTheDocument();
    expect(screen.getByText('goyo_safety')).toBeInTheDocument();
  });

  it('is toasted when a new sender would duplicate one, and adds no row', async () => {
    const press = userEvent.setup();
    const detail = 'Another sender already uses that name';
    mocks.addSupportIdentity.mockRejectedValue(refusal(409, detail));
    const { toasts } = renderPage();
    await screen.findByDisplayValue('GoYo Chat Support');

    await press.type(screen.getByLabelText('A new sender name'), 'GoYo Safety');
    await press.click(screen.getByRole('button', { name: 'Add sender' }));

    await waitFor(() => expect(toasts.error).toHaveBeenCalledWith(detail));
    expect(screen.getAllByRole('radio', { name: /the default sender$/ })).toHaveLength(3);
  });
});

/**
 * What the PATCH route's docstring amounts to on screen.
 *
 * `is_default: false` on the default is a 400 ("Make another sender the
 * default first"); `enabled: false` on the default is a 400 ("The default
 * sender can't be switched off"); and `is_default: true` on a sender that is
 * switched off is a 400 ("Switch this sender on first"). So the default is
 * not a checkbox an admin can clear -- it moves, and only to a sender that is
 * already on. The controls say that rather than offering the refusals.
 */
describe('the default sender', () => {
  it('cannot be un-defaulted or switched off, and a retired sender cannot take over', async () => {
    renderPage();
    await screen.findByDisplayValue('GoYo Chat Support');

    const mine = screen.getByRole('radio', { name: 'Make goyo_support the default sender' });
    expect(mine).toBeChecked();
    expect(mine).toBeDisabled();
    expect(screen.getByRole('checkbox', { name: 'Offer goyo_support to admins' })).toBeDisabled();

    // Switched off, so making it the default would be a 400.
    expect(screen.getByRole('radio', { name: 'Make goyo_help the default sender' }))
      .toBeDisabled();
    // Switched on and not the default: the one sender that can take over.
    expect(screen.getByRole('radio', { name: 'Make goyo_safety the default sender' }))
      .toBeEnabled();
  });

  it('moves when another switched-on sender becomes it', async () => {
    const press = userEvent.setup();
    mocks.updateSupportIdentity.mockResolvedValue({ ...SAFETY, is_default: true });
    renderPage();
    await screen.findByDisplayValue('GoYo Chat Support');

    await press.click(screen.getByRole('radio', { name: 'Make goyo_safety the default sender' }));

    await waitFor(() => expect(mocks.updateSupportIdentity)
      .toHaveBeenCalledWith('goyo_safety', { is_default: true }));
    // The route clears every other default in the same transaction, so the
    // old default has to stop reading as one here too -- and its switch has
    // to come back to life, since it is no longer the one that must stay on.
    expect(await screen.findByRole('radio', { name: 'Make goyo_safety the default sender' }))
      .toBeChecked();
    expect(screen.getByRole('radio', { name: 'Make goyo_support the default sender' }))
      .not.toBeChecked();
    expect(screen.getByRole('checkbox', { name: 'Offer goyo_support to admins' })).toBeEnabled();
  });
});

describe('saved replies', () => {
  it('adds, changes and deletes one, showing what the server kept', async () => {
    const press = userEvent.setup();
    mocks.addSavedReply.mockResolvedValue({ id: 2, title: 'Solved', text: 'Glad that is sorted', sort_order: 2 });
    mocks.updateSavedReply.mockResolvedValue({ id: 2, title: 'All solved', text: 'Glad that is sorted', sort_order: 2 });
    mocks.deleteSavedReply.mockResolvedValue(undefined);
    renderPage();
    expect(await screen.findByText('Date of birth')).toBeInTheDocument();

    await press.click(screen.getByRole('button', { name: 'New reply' }));
    expect(screen.getByRole('button', { name: 'Save reply' })).toBeDisabled();
    await press.type(screen.getByLabelText('Title'), 'Solved');
    await press.type(screen.getByLabelText('Reply'), 'Glad that is sorted');
    await press.click(screen.getByRole('button', { name: 'Save reply' }));
    expect(mocks.addSavedReply).toHaveBeenCalledWith({ title: 'Solved', text: 'Glad that is sorted' });

    await press.click(await screen.findByRole('button', { name: 'Edit Solved' }));
    await press.type(screen.getByLabelText('Title'), '!');
    await press.click(screen.getByRole('button', { name: 'Save reply' }));
    expect(mocks.updateSavedReply).toHaveBeenCalledWith(2, { title: 'Solved!', text: 'Glad that is sorted' });

    await press.click(await screen.findByRole('button', { name: 'Delete All solved' }));
    expect(mocks.deleteSavedReply).not.toHaveBeenCalled();
    await press.click(screen.getByRole('button', { name: 'Delete' }));
    expect(mocks.deleteSavedReply).toHaveBeenCalledWith(2);
    await waitFor(() => expect(screen.queryByText('All solved')).toBeNull());
    expect(screen.getByText('Date of birth')).toBeInTheDocument();
  });

  it('shows them to a role that may not change them, with no controls', async () => {
    renderPage({ permissions: ['case.view', 'case.message'] });
    expect(await screen.findByText('Date of birth')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /new reply|edit|delete/i })).toBeNull();
  });
});
