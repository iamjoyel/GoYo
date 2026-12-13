/**
 * The permission context: what `/api/admin/me` told us, for any component
 * that needs to decide whether to render a control.
 *
 * Split from its provider on purpose, the same way `toast-context.ts` is
 * split from `Toast.tsx`: the eslint config enforces
 * `react-refresh/only-export-components`, so a `.tsx` that exports a
 * component cannot also export a hook. The context and the hook therefore
 * live here, with no JSX, and the provider lives in the `.tsx` beside it.
 *
 * The default grants nothing -- `can` always false, no permissions, no role.
 * That is the point, not an oversight: between the first render and /me
 * answering (or /me failing), a gated control stays hidden rather than
 * appearing and then being taken away. Hidden-then-shown is a UI that
 * settles; shown-then-withdrawn is one that looks broken. Either way the
 * real check is the server's, which answers 403 whatever the panel renders.
 */
import { createContext, useContext } from 'react';
import type { AdminMe } from '../api';
import type { AdminPermission } from '../lib/permissions';

export interface PermsApi {
  /** Who the server says we are, or null until /me answers (or if it failed). */
  me: AdminMe | null;
  permissions: AdminPermission[];
  can: (perm: AdminPermission) => boolean;
  /** The resolved role to gate nav areas with, or null until /me answers. */
  role: string | null;
}

export const PermsContext = createContext<PermsApi>({
  me: null, permissions: [], can: () => false, role: null,
});

export const usePerms = () => useContext(PermsContext);
