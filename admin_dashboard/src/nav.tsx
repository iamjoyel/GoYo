import {
  MessageSquare, LayoutDashboard, BarChart3, Users, UserX, FileText,
  MapPin, Settings, Coins, Inbox, ShieldAlert, ClipboardList,
  SlidersHorizontal,
} from 'lucide-react';
import type { ReactNode } from 'react';
import { canEnter } from './lib/permissions';
import type { NavArea } from './lib/permissions';

/**
 * The one place the panel's navigation is described.
 *
 * It used to live in three: the routes in App.tsx, two arrays in Sidebar.tsx,
 * and a TITLES map in Topbar.tsx. Nothing tied them together, so the title map
 * drifted twice — first missing Analytics, Coins and Support, then Feedback as
 * well, leaving four pages all headed "Dashboard". Adding a route here now
 * feeds the sidebar and the topbar heading at once, and App.tsx reads the same
 * list, so a new page cannot be half-registered.
 */
export interface NavItem {
  /** Route path, exactly as App.tsx registers it. */
  path: string;
  /** Label in the sidebar. */
  name: string;
  /** Heading in the topbar. Defaults to `name` where the two should match. */
  title?: string;
  icon: ReactNode;
  group: 'Overview' | 'Content' | 'System';
  /** Which area of /api/admin this page needs. Defaults to 'panel'. */
  area?: NavArea;
  /**
   * Whether a path *under* this one also gets this title, e.g. the Moderation
   * Centre's /moderation/42. Opt-in, because most pages have nothing beneath
   * them and a path under one of those is genuinely unknown: /users/42 is a
   * route App.tsx never registered, and heading it "User Management" would
   * dress up a Not-found page as a working one. Only a page that really does
   * own its subtree says so here.
   */
  prefix?: boolean;
  /** Reached from another page and left out of the sidebar. It is still here
   *  because the heading and the route come from this list. */
  unlisted?: true;
}

// An absent `area` means 'panel': the general panel, which a Moderator and a
// Support Agent cannot enter at all. Only the three casework/moderation pages
// below say otherwise, so a new page is gated the strictest way by default.
export const NAV: NavItem[] = [
  // First, because it is where the work is. Casework: every role has some, and
  // the server sends each only the kinds it may open.
  { path: '/inbox', name: 'Inbox', icon: <Inbox size={18} />, group: 'Overview', area: 'casework', prefix: true },
  { path: '/', name: 'Dashboard', icon: <LayoutDashboard size={18} />, group: 'Overview' },
  { path: '/analytics', name: 'Analytics', title: 'Analytics & Reports', icon: <BarChart3 size={18} />, group: 'Overview' },
  { path: '/users', name: 'Users', title: 'User Management', icon: <Users size={18} />, group: 'Overview' },
  { path: '/coins', name: 'GoYo Coins', icon: <Coins size={18} />, group: 'Overview' },
  { path: '/deletion-requests', name: 'Deletion Requests', icon: <UserX size={18} />, group: 'Overview' },
  { path: '/content', name: 'Content Manager', icon: <FileText size={18} />, group: 'Content' },
  { path: '/locations', name: 'Locations', title: 'Map Locations', icon: <MapPin size={18} />, group: 'Content' },
  // Panel, not casework, however much it looks like casework: _CASEWORK grants
  // only GET /api/admin/feedback/assignees, not /api/admin/feedback, so the
  // page itself would 403 for a Moderator.
  { path: '/feedback', name: 'Feedback', title: 'Tester feedback', icon: <MessageSquare size={18} />, group: 'Content' },
  // The full, searchable tables behind the Inbox, reached from its More menu.
  { path: '/safety', name: 'Safety records', icon: <ShieldAlert size={18} />, group: 'Content', area: 'moderation', unlisted: true },
  // Casework, not moderation: /api/admin/cases is under _CASEWORK, so a
  // Support Agent -- who has no photo-review and no safety -- still works
  // cases and must be able to reach them.
  { path: '/moderation', name: 'All photo cases', icon: <ClipboardList size={18} />, group: 'Content', area: 'casework', prefix: true, unlisted: true },
  { path: '/settings', name: 'Settings', icon: <Settings size={18} />, group: 'System' },
  // Casework, not moderation, however much `settings.moderation` sounds like
  // the latter. The two answer different questions. The permission says who
  // may CHANGE these lists, and that is a Super Admin alone -- the page gates
  // its own controls on it with `can`. The area says which part of
  // /api/admin a role may enter at all, and this page enters exactly two
  // routes: GET /api/admin/report-categories and GET
  // /api/admin/support-identities, both of which sit in `_CASEWORK` and are
  // behind `case.view`. So a Moderator AND a Support Agent can both load
  // this page in full and read it; 'moderation' would hide it from the
  // Support Agent for no reason the server gives, and the `_MODERATION`
  // regexes (photo-review, photo-reports, safety) are routes this page never
  // calls. What they may do once inside is `can`'s business, not this gate's.
  { path: '/settings/moderation', name: 'Inbox setup', icon: <SlidersHorizontal size={18} />, group: 'System', area: 'casework' },
];

export const NAV_GROUPS: NavItem['group'][] = ['Overview', 'Content', 'System'];

/**
 * The nav entries an admin acting with `role` can actually open.
 *
 * Note the asymmetry with `can`, which is deliberate and looks like a bug:
 * `role` is null until /me answers, and `effectiveRole(null)` is
 * 'super_admin', so before /me lands the FULL nav shows.
 *
 * For an action, unknown means no -- `can` is false until /me answers, so a
 * gated button is never shown and then withdrawn. For navigation, unknown
 * means everything, because every admin that existed before roles has a NULL
 * `admin_role` and is a grandfathered Super Admin: the overwhelmingly common
 * case must not watch its sidebar pop into existence. The cost is that a
 * Moderator may, for one paint, see links that lead to a 403 -- which is
 * exactly what they would get today, before roles reached the panel at all.
 * Shown-then-hidden for the rare restricted role beats hidden-then-shown for
 * everybody.
 */
export const navFor = (role: string | null | undefined): NavItem[] =>
  NAV.filter(item => !item.unlisted && canEnter(role, item.area ?? 'panel'));

/**
 * The topbar heading for a path. An unknown path gets "Not found" rather than
 * falling back to "Dashboard", which is what made the drift invisible: a page
 * with no entry looked like a working Dashboard instead of a missing title.
 *
 * An exact entry is tried first, so a `prefix` page can never steal a title
 * from a path that has one of its own. Only then do the `prefix` entries get
 * a look, and only at a `/`-bounded prefix: `/moderation/42` is a case inside
 * the Moderation Centre, while `/moderationx` is a different word altogether
 * and stays unknown. The longest match wins, so adding a `/moderation/settings`
 * entry later heads that page itself rather than being shadowed by the parent.
 */
export const titleFor = (pathname: string): string => {
  const exact = NAV.find(n => n.path === pathname);
  if (exact) return exact.title ?? exact.name;

  // The boundary is checked on what FOLLOWS the entry's path, not by appending
  // a slash to it: '/' has no `prefix`, but were one ever added, appending
  // would turn it into '//' and match nothing, hiding the mistake instead of
  // making it work. Leaving the remainder to speak keeps the rule one rule.
  let best: NavItem | undefined;
  for (const item of NAV) {
    if (!item.prefix || !pathname.startsWith(item.path)) continue;
    if (!pathname.slice(item.path.length).startsWith('/')) continue;
    if (!best || item.path.length > best.path.length) best = item;
  }
  if (!best) return 'Not found';
  return best.title ?? best.name;
};
