import { useEffect, useMemo, useState } from 'react';
import type { ReactNode } from 'react';
import { api } from '../api';
import type { AdminMe } from '../api';
import { PermsContext } from './perms-context';
import type { PermsApi } from './perms-context';
// Aliased: the value this provider puts on the context is also called `can`,
// and an inner `can` that shadowed the helper would recurse rather than
// answer. The alias keeps the two visibly different things visibly different.
import { can as holds } from '../lib/permissions';

export function PermissionsProvider({ children }: { children: ReactNode }) {
  const [me, setMe] = useState<AdminMe | null>(null);

  useEffect(() => {
    // `cancelled`, not a bare `.then(setMe)`: StrictMode double-invokes
    // effects in dev, so two requests go out and the first one's answer can
    // land after its own tree has been torn down. Whichever answers last
    // would otherwise win, and that is the stale one.
    let cancelled = false;
    api.adminMe()
      .then(fetched => {
        if (!cancelled) setMe(fetched);
      })
      // Swallowed on purpose, with no toast: a /me that fails leaves `me`
      // null, so every gated control stays hidden and every ungated page
      // keeps working. That is a cosmetic degradation, not a security one --
      // the real check is the server's, which answers 403 on the route
      // whatever this panel decided to draw.
      .catch(() => {});
    return () => {
      cancelled = true;
    };
    // Once per mount. /me does not change under a session, and re-fetching
    // on every render would put a request behind every keystroke.
  }, []);

  // Keyed on the fetched `me` alone, so a parent re-render does not hand
  // consumers a new object -- and `can` stays the same function alongside it,
  // which matters for anything that has it in a dependency array.
  const value: PermsApi = useMemo(() => {
    const permissions = me?.permissions ?? [];
    return {
      me,
      permissions,
      can: perm => holds(permissions, perm),
      role: me?.admin_role ?? null,
    };
  }, [me]);

  return <PermsContext.Provider value={value}>{children}</PermsContext.Provider>;
}
