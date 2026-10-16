import { Compass } from 'lucide-react';
import { useLocation, useNavigate } from 'react-router-dom';

/**
 * Shown for any path the router does not recognise.
 *
 * Without it an unknown path matched no route at all, so React Router rendered
 * nothing — not even the sidebar — and a mistyped URL or a stale bookmark gave
 * a completely blank screen with no way back. This renders inside Layout, so
 * the nav stays available.
 */
export function NotFound() {
  const location = useLocation();
  const navigate = useNavigate();

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Page not found</h1>
          <p>Nothing in the admin panel answers to that address.</p>
        </div>
      </div>

      <div className="panel">
        <div className="empty-state">
          <Compass size={32} />
          <p>
            <code style={{ color: 'var(--text)' }}>{location.pathname}</code> does not exist.
            It may have been renamed, or the link that brought you here is out of date.
          </p>
          <button className="btn btn-primary" style={{ marginTop: 14 }} onClick={() => navigate('/')}>
            Back to the dashboard
          </button>
        </div>
      </div>
    </div>
  );
}
