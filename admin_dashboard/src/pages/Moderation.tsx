import { ClipboardList } from 'lucide-react';

/**
 * The Moderation Centre: the reports travellers send about each other's spot
 * photos, gathered into cases an admin works through one at a time.
 *
 * A shell for now, on purpose. The route and the nav entry land first so the
 * sidebar, the topbar heading and `/moderation/:id` are all wired and tested
 * before any data arrives; the case list and the case view follow in the next
 * tasks. It fetches nothing, so an admin who opens it early sees an honest
 * "not built yet" rather than a spinner that never stops.
 */
export function Moderation() {
  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Moderation Centre</h1>
          <p>Reports on travellers' spot photos, gathered into cases to work through.</p>
        </div>
      </div>

      <div className="panel">
        <div className="panel-body">
          <div className="empty-state">
            <ClipboardList size={32} />
            <p>The case list is not built yet. It arrives with the next change.</p>
          </div>
        </div>
      </div>
    </div>
  );
}
