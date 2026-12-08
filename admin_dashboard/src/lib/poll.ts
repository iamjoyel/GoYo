/** Run `load` now and every `ms`, but not while the tab is hidden: a dashboard left
    open in the background kept the server counting all day. Coming back to the tab
    refreshes at once. Returns the clean-up. */
export function pollWhileVisible(load: () => void, ms: number): () => void {
  const tick = () => { if (!document.hidden) load(); };
  load();
  const timer = setInterval(tick, ms);
  document.addEventListener('visibilitychange', tick);
  return () => {
    clearInterval(timer);
    document.removeEventListener('visibilitychange', tick);
  };
}
