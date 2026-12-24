import { useEffect, useState } from 'react';
import { BrowserRouter, Routes, Route, Navigate } from 'react-router-dom';
import { Layout } from './components/Layout';
import { ToastProvider } from './components/Toast';
import { PermissionsProvider } from './components/PermissionsProvider';
import { Dashboard } from './pages/Dashboard';
import { Analytics } from './pages/Analytics';
import { Users } from './pages/Users';
import { Coins } from './pages/Coins';
import { DeletionRequests } from './pages/DeletionRequests';
import { ContentManager } from './pages/ContentManager';
import { Locations } from './pages/Locations';
import { Settings } from './pages/Settings';
import Login from './pages/Login';
import { Inbox } from './pages/Inbox';
import { Feedback } from './pages/Feedback';
import Safety from './pages/Safety';
import { Moderation } from './pages/Moderation';
import { ModerationSettings } from './pages/ModerationSettings';
import { NotFound } from './pages/NotFound';
import { auth } from './auth';
import { usePerms } from './components/perms-context';
import { canEnter } from './lib/permissions';

/** The Dashboard, except for the roles it cannot load for: a Moderator and a
 *  Support Agent used to sign in to a page that only answered 403. */
function Home() {
  const { role } = usePerms();
  return role !== null && !canEnter(role, 'panel') ? <Navigate to="/inbox" replace /> : <Dashboard />;
}

function App() {
  const [session, setSession] = useState(auth.get());

  useEffect(() => {
    const handleLogout = () => setSession(null);
    window.addEventListener('admin_logout', handleLogout);
    return () => window.removeEventListener('admin_logout', handleLogout);
  }, []);

  if (!session) {
    return (
      // No PermissionsProvider here, deliberately: there is no session to ask
      // /me about, the request would come back 401, and the response
      // interceptor answers a 401 with auth.logout() -- a sign-out event
      // raised against a sign-in screen.
      <ToastProvider>
        <Login onLogin={() => setSession(auth.get())} />
      </ToastProvider>
    );
  }

  return (
    <ToastProvider>
      <PermissionsProvider>
        <BrowserRouter>
          <Routes>
            <Route path="/" element={<Layout />}>
              <Route index element={<Home />} />
              <Route path="analytics" element={<Analytics />} />
              <Route path="users" element={<Users />} />
              <Route path="coins" element={<Coins />} />
              <Route path="deletion-requests" element={<DeletionRequests />} />
              <Route path="content" element={<ContentManager />} />
              <Route path="locations" element={<Locations />} />
              <Route path="inbox" element={<Inbox />} />
              <Route path="inbox/:kind/:id" element={<Inbox />} />
              {/* Addresses from before the Inbox, still in bookmarks. */}
              <Route path="support" element={<Navigate to="/inbox?view=messages" replace />} />
              <Route path="photo-review" element={<Navigate to="/inbox?view=photos" replace />} />
              <Route path="feedback" element={<Feedback />} />
              <Route path="safety" element={<Safety />} />
              {/* Both the list and one case, same component: it reads :id
                  itself, so opening a case does not unmount the list around
                  it. The catch-all below would otherwise answer /moderation/42
                  with Not found. */}
              <Route path="moderation" element={<Moderation />} />
              <Route path="moderation/:id" element={<Moderation />} />
              <Route path="settings" element={<Settings />} />
              {/* A page of its own under /settings, not a section of the
                  Settings page: Settings is this admin's own account, while
                  these are two lists the whole panel reads, and a Moderator
                  may open them without being let into /settings at all. */}
              <Route path="settings/moderation" element={<ModerationSettings />} />
              {/* Catch-all inside Layout, so an unknown path keeps the nav and
                  the admin can get back out. Without it the whole route branch
                  failed to match and the screen rendered empty. */}
              <Route path="*" element={<NotFound />} />
            </Route>
          </Routes>
        </BrowserRouter>
      </PermissionsProvider>
    </ToastProvider>
  );
}

export default App;
