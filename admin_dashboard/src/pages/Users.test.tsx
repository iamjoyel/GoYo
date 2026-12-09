import { beforeEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Users } from './Users';
import { auth } from '../auth';
import type { AdminUser } from '../api';
import { ToastContext } from '../components/toast-context';
import { PermsContext } from '../components/perms-context';
import type { PermsApi } from '../components/perms-context';
import type { AdminPermission } from '../lib/permissions';

const mocks = vi.hoisted(() => ({
  getUsers: vi.fn(),
  updateUserRole: vi.fn(),
  updateUserStatus: vi.fn(),
  deleteUser: vi.fn(),
  register: vi.fn(),
  correctUserDob: vi.fn(),
  setAdminRole: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  // strictApi, not `{ ...actual.api, ...mocks }`: anything this file forgets
  // to stub must fail here rather than quietly reach the network.
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const user = (over: Partial<AdminUser> & { id: number }): AdminUser => ({
  user_name: `user${over.id}`,
  email: `user${over.id}@example.com`,
  role: 'User',
  status: 'Active',
  joined: '2026-01-01',
  ...over,
});

const ME = user({ id: 1, user_name: 'goyo_admin', email: 'admin@goyo.com', role: 'Admin' });
const TRAVELLER = user({ id: 2, user_name: 'traveller', email: 'traveller@example.com' });
const SUSPENDED = user({ id: 3, user_name: 'sam', email: 'sam@example.com', status: 'Suspended' });
const OTHER_ADMIN = user({ id: 4, user_name: 'dana', email: 'dana@example.com', role: 'Admin' });

const ROWS = [ME, TRAVELLER, SUSPENDED, OTHER_ADMIN];

/**
 * Opens the role dropdown in one account's row and returns that menu.
 *
 * Scoped to the row, because every other row has a trigger button carrying
 * its own role name — a document-wide query for "Admin" matches those too.
 */
async function openRoleMenu(email: string, press: ReturnType<typeof userEvent.setup>) {
  const row = (await screen.findByText(email)).closest('tr')!;
  // Second column is Role; before it opens, its only control is the trigger.
  const cell = within(row).getAllByRole('cell')[1];
  await press.click(within(cell).getByRole('button'));
  const menu = cell.querySelector('.dropdown-menu');
  if (!menu) throw new Error(`the role menu did not open for ${email}`);
  return menu as HTMLElement;
}

beforeEach(() => {
  // `restoreMocks` wipes implementations between tests, so they are set here
  // rather than once at the top.
  mocks.getUsers.mockResolvedValue({ users: ROWS, total: ROWS.length });
  mocks.updateUserRole.mockResolvedValue(TRAVELLER);
  auth.save({
    user_name: ME.user_name, email: ME.email, role: 'Admin', token: 'test-token',
  });
});

describe('changing a role', () => {
  it('saves a change that does not touch Admin without asking', async () => {
    const press = userEvent.setup();
    render(<Users />);
    const menu = await openRoleMenu(TRAVELLER.email, press);

    await press.click(within(menu).getByRole('button', { name: /^host/i }));

    await waitFor(() => expect(mocks.updateUserRole).toHaveBeenCalledWith(TRAVELLER.id, 'Host'));
    // A confirmation on every harmless change is one people learn to click
    // through, including the one that matters.
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  /**
   * Audit finding B6. Promoting someone hands over every screen in this
   * panel -- moderation decisions, deletion requests, the lot -- and it used
   * to be one click in a dropdown with no confirmation at all.
   */
  it('asks before granting admin access, and sends nothing until confirmed', async () => {
    const press = userEvent.setup();
    render(<Users />);
    const menu = await openRoleMenu(TRAVELLER.email, press);

    await press.click(within(menu).getByRole('button', { name: /^admin/i }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('heading', { name: /give admin access/i }))
      .toBeInTheDocument();
    // What the promotion actually does: the backend sets a newly promoted
    // admin to Read-only on purpose, so the old promise that they could
    // "read and change everything in this panel" was describing a power the
    // server does not hand over.
    expect(within(dialog).getByText(/read-only admin/i)).toBeInTheDocument();
    expect(within(dialog).queryByText(/change everything in this panel/i))
      .not.toBeInTheDocument();
    expect(mocks.updateUserRole).not.toHaveBeenCalled();

    await press.click(within(dialog).getByRole('button', { name: /give admin access/i }));
    await waitFor(() => expect(mocks.updateUserRole).toHaveBeenCalledWith(TRAVELLER.id, 'Admin'));
  });

  it('cancelling the promotion sends nothing', async () => {
    const press = userEvent.setup();
    render(<Users />);
    const menu = await openRoleMenu(TRAVELLER.email, press);
    await press.click(within(menu).getByRole('button', { name: /^admin/i }));

    const dialog = await screen.findByRole('dialog');
    await press.click(within(dialog).getByRole('button', { name: /cancel/i }));

    expect(mocks.updateUserRole).not.toHaveBeenCalled();
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
  });

  it('asks before taking admin access away', async () => {
    const press = userEvent.setup();
    render(<Users />);
    const menu = await openRoleMenu(OTHER_ADMIN.email, press);

    await press.click(within(menu).getByRole('button', { name: /^user/i }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('heading', { name: /remove admin access/i }))
      .toBeInTheDocument();
    expect(mocks.updateUserRole).not.toHaveBeenCalled();
  });

  /**
   * The gate wants Admin AND Active, and since A9 so does the emailed-code
   * door, so the backend refuses this with a 400. Offering it anyway walked
   * an admin through a confirmation to reach an error toast.
   */
  it('will not offer Admin for an account that is not Active', async () => {
    const press = userEvent.setup();
    render(<Users />);
    const menu = await openRoleMenu(SUSPENDED.email, press);

    const adminItem = within(menu).getByRole('button', { name: /^admin/i });
    expect(adminItem).toBeDisabled();
    expect(adminItem).toHaveAttribute('title', expect.stringContaining('Suspended'));
    // The harmless ones stay available.
    expect(within(menu).getByRole('button', { name: /^host/i })).toBeEnabled();
  });
});

describe('the list itself', () => {
  it('tells a failed load from an empty one', async () => {
    mocks.getUsers.mockRejectedValue(new Error('network down'));
    render(<Users />);

    expect(await screen.findByText(/could not be loaded/i)).toBeInTheDocument();
    // "No users match your search." would be a claim about the data.
    expect(screen.queryByText(/no users match/i)).not.toBeInTheDocument();
  });

  it('asks the server for the page, search and status on screen', async () => {
    mocks.getUsers.mockResolvedValue({ users: ROWS, total: 20 });
    const press = userEvent.setup();
    render(<Users />);
    await screen.findByText(TRAVELLER.email);
    expect(screen.getByText('Showing 1–8 of 20 users')).toBeInTheDocument();

    await press.click(screen.getByRole('button', { name: 'Next' }));
    await waitFor(() => expect(mocks.getUsers).toHaveBeenLastCalledWith(
      { page: 2, page_size: 8, q: '', status: '' }));

    // A new search or filter starts from the first page.
    await press.type(screen.getByPlaceholderText(/search by name/i), 'sam');
    await press.click(screen.getByRole('button', { name: 'Suspended' }));
    await waitFor(() => expect(mocks.getUsers).toHaveBeenLastCalledWith(
      { page: 1, page_size: 8, q: 'sam', status: 'Suspended' }));
  });

  it('steps back when the page on screen no longer exists', async () => {
    mocks.getUsers.mockResolvedValue({ users: ROWS, total: 9 });
    const press = userEvent.setup();
    render(<Users />);
    await screen.findByText(TRAVELLER.email);
    mocks.getUsers.mockResolvedValue({ users: [], total: 8 });
    await press.click(screen.getByRole('button', { name: 'Next' }));
    await waitFor(() => expect(mocks.getUsers).toHaveBeenLastCalledWith(
      expect.objectContaining({ page: 1 })));
  });

  it('does not own the role dropdown for the signed-in admin', async () => {
    const press = userEvent.setup();
    render(<Users />);
    const row = (await screen.findByText(ME.email)).closest('tr')!;
    const cells = within(row).getAllByRole('cell');
    expect(within(cells[1]).getByRole('button')).toBeDisabled();
    // Nothing to open, so nothing to confirm.
    await press.click(within(cells[1]).getByRole('button'));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });
});

describe('correcting a date of birth', () => {
  // Travellers can no longer change a stored date of birth (clearing one let an
  // under-18 account into Connect); support corrects it from here, after a
  // request in Help. The panel is given the new date, never shown the old one.
  async function openCorrection(email: string, press: ReturnType<typeof userEvent.setup>) {
    const row = (await screen.findByText(email)).closest('tr')!;
    await press.click(within(row).getByRole('button', { name: /correct date of birth/i }));
    return screen.getByRole('dialog');
  }

  it('saves the corrected date for that account', async () => {
    mocks.correctUserDob.mockResolvedValue(TRAVELLER);
    const press = userEvent.setup();
    render(<Users />);
    const dialog = await openCorrection(TRAVELLER.email, press);

    const field = within(dialog).getByLabelText(/corrected date of birth/i);
    // A date input takes a whole value, not keystrokes.
    fireEvent.change(field, { target: { value: '1999-07-08' } });
    await press.click(within(dialog).getByRole('button', { name: /save date/i }));

    await waitFor(() => expect(mocks.correctUserDob).toHaveBeenCalledWith(TRAVELLER.id, '1999-07-08'));
  });

  it('will not save without a date', async () => {
    const press = userEvent.setup();
    render(<Users />);
    const dialog = await openCorrection(TRAVELLER.email, press);

    expect(within(dialog).getByRole('button', { name: /save date/i })).toBeDisabled();
    expect(mocks.correctUserDob).not.toHaveBeenCalled();
  });

  it('names the account it is changing', async () => {
    const press = userEvent.setup();
    render(<Users />);
    const dialog = await openCorrection(TRAVELLER.email, press);
    expect(within(dialog).getByText(new RegExp(TRAVELLER.email))).toBeInTheDocument();
  });
});

/**
 * An address that is tied up (an account holds it, even a deleted one, or data is
 * still filed under it) is a 409 with one generic message, never the reason.
 * The form must show it and keep what was typed, like any other refusal.
 */
describe('adding a user', () => {
  it('shows a tied-up address as the server words it and keeps the form open', async () => {
    const detail = "This email can't be used for an account yet. Contact support.";
    mocks.register.mockRejectedValue(Object.assign(
      new Error('Request failed with status code 409'),
      { isAxiosError: true, response: { status: 409, data: { detail } } }));
    const toasts = { success: vi.fn(), error: vi.fn() };
    const press = userEvent.setup();
    render(<ToastContext.Provider value={toasts}><Users /></ToastContext.Provider>);
    await screen.findByText(TRAVELLER.email);

    await press.click(screen.getByRole('button', { name: /add user/i }));
    const dialog = screen.getByRole('dialog');
    const [name, email, password] = within(dialog).getAllByRole('textbox')
      .concat(Array.from(dialog.querySelectorAll<HTMLInputElement>('input[type=password]')));
    await press.type(name, 'newcomer');
    await press.type(email, 'taken@example.com');
    await press.type(password, 'newcomer-pw');
    await press.click(within(dialog).getByRole('button', { name: /create user/i }));

    await waitFor(() => expect(toasts.error).toHaveBeenCalledWith(detail));
    expect(toasts.success).not.toHaveBeenCalled();
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    expect(within(screen.getByRole('dialog')).getByDisplayValue('taken@example.com')).toBeInTheDocument();
    expect(auth.get()?.token).toBe('test-token');
  });
});

/**
 * The panel role (`admin_role`: Super Admin, Moderator, …) is a second and
 * separate thing from the account role in the same cell (`role`: User, Host,
 * Admin), and it means nothing except on an Admin.
 *
 * Every rule about it belongs to the server -- you cannot change your own,
 * and the last Super Admin cannot be demoted -- because the server is the
 * only place that can decide either without racing itself. What these tests
 * check is the panel's half: that the control is offered to the people whose
 * request would actually succeed, and that the server's answer, including a
 * refusal, is what the admin ends up looking at.
 */
describe('the panel role picker', () => {
  const PICKER = `Panel role for ${OTHER_ADMIN.email}`;

  /**
   * The context directly, not `PermissionsProvider`: that provider fetches
   * /me, which would make every case here a test of that request as well.
   * The picker reads one thing off the context, so one thing is supplied.
   */
  function renderAs(permissions: AdminPermission[]) {
    const toasts = { success: vi.fn(), error: vi.fn() };
    const perms: PermsApi = {
      me: null,
      permissions,
      can: perm => permissions.includes(perm),
      role: null,
    };
    render(
      <PermsContext.Provider value={perms}>
        <ToastContext.Provider value={toasts}><Users /></ToastContext.Provider>
      </PermsContext.Provider>,
    );
    return toasts;
  }

  it('is absent for an admin who cannot manage roles', async () => {
    renderAs([]);
    await screen.findByText(OTHER_ADMIN.email);
    // A Read-only or Support Agent admin is 403'd on this route, so a picker
    // in front of them is a control that can only ever fail.
    expect(screen.queryByLabelText(PICKER)).not.toBeInTheDocument();
  });

  it('appears on an Admin row only', async () => {
    renderAs(['roles.manage']);
    expect(await screen.findByLabelText(PICKER)).toBeInTheDocument();
    // A traveller has no panel role to set; the server answers that attempt
    // with "Make this account an Admin first".
    expect(screen.queryByLabelText(`Panel role for ${TRAVELLER.email}`))
      .not.toBeInTheDocument();
  });

  /**
   * Your own row shows the role you are acting with, but cannot change it:
   * the server refuses that outright, so an enabled select there is a control
   * whose only possible outcome is a toast. Hiding it instead would leave a
   * Super Admin unable to see which role they hold.
   */
  it('shows your own role but will not let you change it', async () => {
    renderAs(['roles.manage']);
    const mine = await screen.findByLabelText(`Panel role for ${ME.email}`);
    expect(mine).toBeDisabled();
    expect(mine).toHaveDisplayValue('Super Admin');
    // Somebody else's row is still live -- it is self that is special, not
    // the picker.
    expect(screen.getByLabelText(PICKER)).toBeEnabled();
  });

  it('reads Super Admin for an admin from before roles existed', async () => {
    renderAs(['roles.manage']);
    // A null `admin_role` on an Admin is grandfathered, not unset: an empty
    // select would read as "no role" for someone who holds the highest one.
    expect(await screen.findByLabelText(PICKER)).toHaveDisplayValue('Super Admin');
  });

  it('sends the chosen role for that account and shows what came back', async () => {
    mocks.setAdminRole.mockResolvedValue({ ...OTHER_ADMIN, admin_role: 'moderator' });
    const press = userEvent.setup();
    renderAs(['roles.manage']);

    await press.selectOptions(await screen.findByLabelText(PICKER), 'moderator');

    // The id and the value that becomes the `{ admin_role }` body. Which URL
    // carries them is api.setAdminRole's business, and api.test.ts's.
    await waitFor(() => expect(mocks.setAdminRole)
      .toHaveBeenCalledWith(OTHER_ADMIN.id, 'moderator'));
    expect(await screen.findByLabelText(PICKER)).toHaveDisplayValue('Moderator');
  });

  /**
   * The one that matters. Demoting the last Super Admin would leave nobody
   * able to hand the role back, so the server refuses with a 409 -- and the
   * row has to go on showing the role the server still holds. Nothing is set
   * optimistically, so there is nothing to undo: the select re-renders from
   * the state the failed request never touched.
   */
  it('keeps the row as it was and says what the server said on a refusal', async () => {
    const detail = 'Cannot remove the last Super Admin';
    mocks.setAdminRole.mockRejectedValue(Object.assign(
      new Error('Request failed with status code 409'),
      { isAxiosError: true, response: { status: 409, data: { detail } } }));
    const press = userEvent.setup();
    const toasts = renderAs(['roles.manage']);

    await press.selectOptions(await screen.findByLabelText(PICKER), 'read_only');

    await waitFor(() => expect(toasts.error).toHaveBeenCalledWith(detail));
    expect(toasts.success).not.toHaveBeenCalled();
    expect(screen.getByLabelText(PICKER)).toHaveDisplayValue('Super Admin');
  });
});
