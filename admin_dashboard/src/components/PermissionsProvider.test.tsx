import { StrictMode } from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, render, screen } from '@testing-library/react';
import { PermissionsProvider } from './PermissionsProvider';
import { usePerms } from './perms-context';
import type { AdminMe } from '../api';

const mocks = vi.hoisted(() => ({
  adminMe: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

/**
 * A promise this test resolves by hand.
 *
 * The first render is the whole point of two of these cases, and a
 * `mockResolvedValue` is already settled by the time the effect runs, so
 * there would be no "before /me answered" to assert on.
 */
function deferred<T>() {
  let settle!: (value: T) => void;
  let fail!: (reason: unknown) => void;
  const promise = new Promise<T>((resolve, reject) => {
    settle = resolve;
    fail = reject;
  });
  return { promise, settle, fail };
}

const SUPER: AdminMe = {
  email: 'admin@goyo.com',
  user_name: 'goyo_admin',
  admin_role: 'super_admin',
  role_label: 'Super Admin',
  permissions: [
    'case.view', 'case.manage', 'case.message', 'evidence.view',
    'photo.moderate', 'photo.remove', 'account.restrict', 'account.suspend',
    'settings.moderation', 'roles.manage',
  ],
};

/**
 * A Support Agent, for the other half of the `can` assertion: `can` reads the
 * list the server sent, not the role name beside it, so the role that is
 * *missing* a permission is the only way to pin the false case honestly.
 */
const AGENT: AdminMe = {
  email: 'agent@goyo.com',
  user_name: 'goyo_agent',
  admin_role: 'support_agent',
  role_label: 'Support Agent',
  permissions: ['case.view', 'case.manage', 'case.message'],
};

function Probe() {
  const { me, permissions, can, role } = usePerms();
  return (
    <div>
      <p>panel is here</p>
      <p data-testid="role">{role ?? 'no role'}</p>
      <p data-testid="email">{me?.email ?? 'nobody'}</p>
      <p data-testid="count">{permissions.length}</p>
      <p data-testid="roles.manage">{can('roles.manage') ? 'yes' : 'no'}</p>
      <p data-testid="case.view">{can('case.view') ? 'yes' : 'no'}</p>
    </div>
  );
}

const renderProvider = () => render(
  <PermissionsProvider>
    <Probe />
  </PermissionsProvider>,
);

const seen = (key: string) => screen.getByTestId(key).textContent;

/**
 * Two of these cases assert on silence -- a swallowed rejection and a late
 * resolve into an unmounted tree both show up as nothing at all unless
 * React or the browser complains, and both complain through console.error.
 * So it is spied on for every case here, and restored after each.
 */
let logged: ReturnType<typeof vi.spyOn>;

beforeEach(() => {
  mocks.adminMe.mockReset();
  logged = vi.spyOn(console, 'error').mockImplementation(() => {});
});

afterEach(() => {
  logged.mockRestore();
});

describe('PermissionsProvider', () => {
  it('renders its children before /me has answered', async () => {
    const me = deferred<AdminMe>();
    mocks.adminMe.mockReturnValue(me.promise);

    renderProvider();

    // Nothing gates the tree on the request: a /me that is slow, or that
    // never answers at all, must not black out a panel whose pages work.
    expect(screen.getByText('panel is here')).toBeInTheDocument();
    expect(seen('role')).toBe('no role');
    expect(seen('roles.manage')).toBe('no');

    await act(async () => {
      me.settle(SUPER);
    });
    expect(seen('role')).toBe('super_admin');
  });

  it('hands out what /me sent once it answers', async () => {
    mocks.adminMe.mockResolvedValue(SUPER);

    renderProvider();
    await act(async () => {});

    expect(seen('email')).toBe('admin@goyo.com');
    expect(seen('role')).toBe('super_admin');
    expect(seen('count')).toBe('10');
    expect(seen('roles.manage')).toBe('yes');
  });

  it('refuses a permission the server did not send', async () => {
    mocks.adminMe.mockResolvedValue(AGENT);

    renderProvider();
    await act(async () => {});

    expect(seen('role')).toBe('support_agent');
    expect(seen('case.view')).toBe('yes');
    expect(seen('roles.manage')).toBe('no');
  });

  it('keeps the children and grants nothing, quietly, when /me fails', async () => {
    const me = deferred<AdminMe>();
    mocks.adminMe.mockReturnValue(me.promise);

    renderProvider();
    await act(async () => {
      me.fail(new Error('403 Forbidden'));
    });

    expect(screen.getByText('panel is here')).toBeInTheDocument();
    expect(seen('email')).toBe('nobody');
    expect(seen('role')).toBe('no role');
    expect(seen('count')).toBe('0');
    expect(seen('roles.manage')).toBe('no');
    // Swallowed, not rethrown: an unhandled rejection here would be an
    // error overlay over a panel that is otherwise perfectly usable.
    expect(logged).not.toHaveBeenCalled();
  });

  it('asks /me exactly once for one mount', async () => {
    mocks.adminMe.mockResolvedValue(SUPER);

    const { rerender } = renderProvider();
    await act(async () => {});
    rerender(
      <PermissionsProvider>
        <Probe />
      </PermissionsProvider>,
    );
    await act(async () => {});

    expect(mocks.adminMe).toHaveBeenCalledTimes(1);
  });

  it('ignores the answer to a request whose mount has been torn down', async () => {
    // StrictMode double-invokes effects, so two requests go out and the first
    // one's cleanup has already run by the time its answer lands. The
    // cancelled flag is what makes that stale answer a no-op; without it
    // whichever request resolves LAST wins, which here is the wrong admin.
    const first = deferred<AdminMe>();
    const second = deferred<AdminMe>();
    mocks.adminMe
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise);

    render(
      <StrictMode>
        <PermissionsProvider>
          <Probe />
        </PermissionsProvider>
      </StrictMode>,
    );
    expect(mocks.adminMe).toHaveBeenCalledTimes(2);

    await act(async () => {
      second.settle(AGENT);
    });
    await act(async () => {
      first.settle(SUPER);
    });

    expect(seen('role')).toBe('support_agent');
    expect(logged).not.toHaveBeenCalled();
  });

  it('does not write state into a tree that has unmounted', async () => {
    const me = deferred<AdminMe>();
    mocks.adminMe.mockReturnValue(me.promise);

    const { unmount } = renderProvider();
    unmount();
    await act(async () => {
      me.settle(SUPER);
    });

    // Nothing thrown and nothing logged. React 18 dropped the "state update
    // on an unmounted component" warning, so this case cannot catch a
    // missing flag on its own -- the StrictMode case above is the one that
    // does. It is still worth keeping: a late answer must be harmless, and
    // that is exactly what a session signed out mid-request produces.
    expect(logged).not.toHaveBeenCalled();
  });
});
