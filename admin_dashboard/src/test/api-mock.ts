type Api = typeof import('../api')['api'];

/**
 * An `api` object where anything a test did not stub fails instead of
 * reaching the network.
 *
 * Spreading the real `api` and overriding a few methods looks harmless and is
 * not: every method left alone is still the real one, so a component that
 * calls it during a test makes an actual request. That was not hypothetical
 * here. `Topbar` fetches deletion requests on mount, so the App tests sent
 * `GET /api/admin/deletion-requests` to whatever was listening on
 * localhost:8000 and left `admin_auth_denied` rows in a developer's audit
 * log. They passed only because jsdom's CORS preflight was refused, which
 * turned the 401 into an opaque network error that the response interceptor
 * ignores -- let that preflight ever succeed and the interceptor signs the
 * session out in the middle of a test about the session guard.
 *
 * A rejected promise rather than a thrown error: these are called from
 * effects and click handlers that already have a `.catch`, so throwing
 * synchronously would break rendering instead of reporting the real problem.
 * The message names the method so the fix is obvious.
 */
export function strictApi(real: Api, stubs: Partial<Record<keyof Api, unknown>>): Api {
  const guarded: Record<string, unknown> = {};
  for (const name of Object.keys(real)) {
    guarded[name] = () =>
      Promise.reject(new Error(
        `api.${name}() was called but this test does not stub it. Add it to the ` +
        'test\'s mocks — leaving it out lets the call reach axios.',
      ));
  }
  return { ...guarded, ...stubs } as Api;
}
