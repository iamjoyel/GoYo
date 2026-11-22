// The API origin a production build may be made with. api.ts falls back to
// http://localhost:8000 when VITE_API_ORIGIN is unset, which is right for
// `npm run dev` and wrong for anything shipped: the bundle then sends login
// requests to the admin's own machine (admin audit D1). vite.config.ts calls
// this for every production build, so such a bundle can't be made.
//
// Add an origin here only together with public/_headers' connect-src.
export const RELEASE_API_ORIGINS = ['https://api.goyonders.com'];

export function checkReleaseApiOrigin(value: string | undefined): string {
  const fix = `Set VITE_API_ORIGIN to one of: ${RELEASE_API_ORIGINS.join(', ')}.`;
  if (!value || !value.trim()) {
    throw new Error(`VITE_API_ORIGIN is not set for a production build, so the panel would call http://localhost:8000. ${fix}`);
  }
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new Error(`VITE_API_ORIGIN "${value}" is not a URL. ${fix}`);
  }
  if (url.protocol !== 'https:') {
    throw new Error(`VITE_API_ORIGIN "${value}" must use https. ${fix}`);
  }
  // api.ts appends "/api/admin", so a path or trailing slash breaks every call.
  if (value !== url.origin) {
    throw new Error(`VITE_API_ORIGIN "${value}" must be a bare origin, with no path or trailing slash. ${fix}`);
  }
  if (!RELEASE_API_ORIGINS.includes(url.origin)) {
    throw new Error(`VITE_API_ORIGIN "${value}" is not an allowed API origin. ${fix}`);
  }
  return value;
}
