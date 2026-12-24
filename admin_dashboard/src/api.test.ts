import axios, { AxiosError } from 'axios';
import type { AxiosAdapter, AxiosResponse, InternalAxiosRequestConfig } from 'axios';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { api, API_ORIGIN, imageUrl } from './api';
import type { AdminMe } from './api';
import { auth } from './auth';
import type { AdminSession } from './auth';

const SESSION: AdminSession = {
  user_name: 'goyo_admin',
  email: 'admin@goyo.com',
  role: 'Admin',
  token: 'test-token',
};

/**
 * A stand-in transport, so the interceptors run exactly as they do in the
 * browser while nothing leaves the process.
 *
 * Swapping the adapter rather than mocking the `axios` module is deliberate:
 * the request and response interceptors are registered on the real axios
 * instance when `api.ts` is imported, and a module mock would replace the
 * very thing under test.
 */
const sent: InternalAxiosRequestConfig[] = [];
let respond: (config: InternalAxiosRequestConfig) => Promise<AxiosResponse>;

const reply = (config: InternalAxiosRequestConfig, status: number): AxiosResponse => ({
  data: {}, status, statusText: '', headers: {}, config,
});

const originalAdapter = axios.defaults.adapter;
beforeAll(() => {
  axios.defaults.adapter = (async (config: InternalAxiosRequestConfig) => {
    sent.push(config);
    const response = await respond(config);
    // An adapter owns `validateStatus`: axios's own transports call settle()
    // inside themselves, so a stand-in that simply resolves would hand a 401
    // back as a success and the response interceptor would never run -- which
    // is most of what these tests are here to exercise.
    if (config.validateStatus && !config.validateStatus(response.status)) {
      throw new AxiosError(
        `Request failed with status code ${response.status}`,
        AxiosError.ERR_BAD_REQUEST,
        config,
        null,
        response,
      );
    }
    return response;
  }) as AxiosAdapter;
});
afterAll(() => {
  axios.defaults.adapter = originalAdapter;
});
beforeEach(() => {
  sent.length = 0;
  respond = async config => reply(config, 200);
});

const authHeader = (config: InternalAxiosRequestConfig) =>
  config.headers.get('Authorization');

describe('queryString, through the export URL that returns it unsent', () => {
  it('leaves no trailing "?" for an empty query', () => {
    // A bare "?" is a different string to caches, logs and ETag comparisons,
    // for a request that filters nothing.
    expect(api.feedbackExportUrl({})).toBe(`${API_ORIGIN}/api/admin/feedback/export.csv`);
  });

  it('serialises the values that are set', () => {
    expect(api.feedbackExportUrl({ page: 2, page_size: 25 }))
      .toBe(`${API_ORIGIN}/api/admin/feedback/export.csv?page=2&page_size=25`);
  });

  it('drops undefined, null and blank rather than sending them empty', () => {
    // The backend would otherwise have to tell `status=` apart from "no
    // status filter", which is a distinction nobody wants to maintain twice.
    expect(api.feedbackExportUrl({ q: '', status: undefined, kind: '   ', page: 1 }))
      .toBe(`${API_ORIGIN}/api/admin/feedback/export.csv?page=1`);
  });

  it('trims the values it keeps', () => {
    expect(api.feedbackExportUrl({ q: '  crash on rotate  ' }))
      .toBe(`${API_ORIGIN}/api/admin/feedback/export.csv?q=crash+on+rotate`);
  });

  it('encodes characters that would otherwise change the query', () => {
    expect(api.feedbackExportUrl({ q: 'a&b=c' }))
      .toBe(`${API_ORIGIN}/api/admin/feedback/export.csv?q=a%26b%3Dc`);
  });

  it('keeps a zero', () => {
    // The emptiness check runs on the *string*, so 0 survives where a check
    // on the raw value would have silently dropped it.
    expect(api.feedbackExportUrl({ page: 0 }))
      .toBe(`${API_ORIGIN}/api/admin/feedback/export.csv?page=0`);
  });
});

describe('imageUrl', () => {
  it('has nothing to show for an empty path', () => {
    expect(imageUrl(undefined)).toBeUndefined();
    expect(imageUrl(null)).toBeUndefined();
    expect(imageUrl('')).toBeUndefined();
  });

  it('resolves a stored path against the API origin', () => {
    expect(imageUrl('/uploads/a.png')).toBe(`${API_ORIGIN}/uploads/a.png`);
    expect(imageUrl('uploads/a.png')).toBe(`${API_ORIGIN}/uploads/a.png`);
  });

  it('passes through our own two origins', () => {
    expect(imageUrl(`${API_ORIGIN}/uploads/a.png`)).toBe(`${API_ORIGIN}/uploads/a.png`);
    expect(imageUrl('https://media.goyonders.com/a.png'))
      .toBe('https://media.goyonders.com/a.png');
  });

  /**
   * Audit finding A10. Any absolute URL that reached a record used to be
   * rendered, so a hand-edited row or a restored backup could make an admin's
   * browser fetch from a third party -- telling that third party an admin had
   * the page open. `undefined` and not `''`: React then omits the attribute
   * instead of warning about an empty src on every render.
   */
  it('refuses an origin that is not ours', () => {
    expect(imageUrl('https://evil.example/a.png')).toBeUndefined();
    expect(imageUrl('http://tracker.test/pixel.gif')).toBeUndefined();
  });

  it('is not fooled by a lookalike host', () => {
    expect(imageUrl('https://media.goyonders.com.evil.example/a.png')).toBeUndefined();
    expect(imageUrl('https://evil.example/?x=https://media.goyonders.com')).toBeUndefined();
  });

  it('returns nothing for an unparseable absolute URL', () => {
    expect(imageUrl('https://')).toBeUndefined();
  });

  it('treats a non-http string as a path, never as a scheme', () => {
    // `javascript:` never survives as a scheme: it fails the http(s) test and
    // is resolved as a relative path, so the worst case is a 404 image.
    expect(imageUrl('javascript:alert(1)')).toBe(`${API_ORIGIN}/javascript:alert(1)`);
  });
});

describe('the request interceptor', () => {
  it('attaches the session token to our own origin', async () => {
    auth.save(SESSION);
    await api.getStats();
    expect(authHeader(sent[0])).toBe('Bearer test-token');
  });

  it('sends no Authorization when signed out', async () => {
    await api.getStats();
    expect(authHeader(sent[0])).toBeFalsy();
  });

  it('never attaches the token to a third-party origin', async () => {
    // The guard is `config.url?.startsWith(API_ORIGIN)`. Without it, any call
    // this app makes elsewhere would hand over a live admin credential.
    auth.save(SESSION);
    await axios.get('https://example.test/anything');
    expect(authHeader(sent[0])).toBeFalsy();
  });
});

describe('the response interceptor', () => {
  it('signs out on a 401 from the admin API', async () => {
    auth.save(SESSION);
    respond = async config => reply(config, 401);
    await expect(api.getStats()).rejects.toThrow();
    expect(auth.get()).toBeNull();
  });

  it('leaves the session alone on a 401 from somewhere else', async () => {
    // Asking for a sign-in code with a stale address is a 4xx about that
    // request, not a verdict on the session the admin already has.
    auth.save(SESSION);
    respond = async config => reply(config, 401);
    await expect(api.requestCode('someone@example.com')).rejects.toThrow();
    expect(auth.get()).toEqual(SESSION);
  });

  it('does not sign out on a server error', async () => {
    auth.save(SESSION);
    respond = async config => reply(config, 500);
    await expect(api.getStats()).rejects.toThrow();
    expect(auth.get()).toEqual(SESSION);
  });
});

describe('signOut', () => {
  /**
   * Audit finding A1: the panel used to call `auth.logout()`, which clears
   * localStorage and nothing else, so the token stayed valid server-side for
   * the rest of its 12 hours.
   */
  it('revokes the session on the server before dropping it here', async () => {
    auth.save(SESSION);
    await api.signOut();
    expect(sent.map(c => c.url)).toContain(`${API_ORIGIN}/api/auth/logout`);
    expect(sent[0].method).toBe('post');
    expect(auth.get()).toBeNull();
  });

  it('still signs out locally when the revoke fails', async () => {
    // Expired, already revoked, or the network is down: staying signed in on
    // this machine is the one outcome that helps nobody.
    auth.save(SESSION);
    respond = async () => { throw new Error('network down'); };
    await api.signOut();
    expect(auth.get()).toBeNull();
  });
});

/**
 * Trailheads hang off a place, routes off a trailhead, and both previews are
 * stateless. Pinned here because the panel's own tests stub `api` and would
 * never notice a wrong path or verb.
 */
describe('trailhead endpoints', () => {
  const ADMIN = `${API_ORIGIN}/api/admin`;
  const last = () => sent[sent.length - 1];
  const body = () => JSON.parse(String(last().data));

  it('lists and creates under the place', async () => {
    await api.getTrailheads(7);
    expect(last().method).toBe('get');
    expect(last().url).toBe(`${ADMIN}/places/7/trailheads`);

    await api.createTrailhead(7, {
      name: 'Dunsapie car park', description: '', latitude: 55.94, longitude: -3.15, is_recommended: true,
    });
    expect(last().method).toBe('post');
    expect(last().url).toBe(`${ADMIN}/places/7/trailheads`);
    expect(body()).toMatchObject({ name: 'Dunsapie car park', latitude: 55.94, is_recommended: true });
  });

  it('sends only the fields a trailhead update changes', async () => {
    // The backend writes exclude_unset, so anything sent here is written.
    await api.updateTrailhead(3, { is_recommended: true });
    expect(last().method).toBe('put');
    expect(last().url).toBe(`${ADMIN}/trailheads/3`);
    expect(body()).toEqual({ is_recommended: true });

    await api.deleteTrailhead(3);
    expect(last().method).toBe('delete');
    expect(last().url).toBe(`${ADMIN}/trailheads/3`);
  });

  it('creates, updates and deletes routes', async () => {
    const points: [number, number, number | null][] = [[55.94, -3.15, null], [55.95, -3.16, null]];
    await api.createRoute(3, { name: 'Main path', source: 'pasted', terrain: 'normal', points, is_primary: true });
    expect(last().method).toBe('post');
    expect(last().url).toBe(`${ADMIN}/trailheads/3/routes`);
    expect(body()).toMatchObject({ source: 'pasted', points });

    await api.updateRoute(5, { terrain: 'rough' });
    expect(last().method).toBe('put');
    expect(last().url).toBe(`${ADMIN}/routes/5`);
    expect(body()).toEqual({ terrain: 'rough' });

    await api.deleteRoute(5);
    expect(last().method).toBe('delete');
    expect(last().url).toBe(`${ADMIN}/routes/5`);
  });

  it('previews a path and an OSM import', async () => {
    await api.previewRoute({ points: [[55.94, -3.15, null], [55.95, -3.16, 40]], terrain: 'normal' });
    expect(last().method).toBe('post');
    expect(last().url).toBe(`${ADMIN}/routes/preview`);

    await api.previewOsmRoute(3);
    expect(last().method).toBe('post');
    expect(last().url).toBe(`${ADMIN}/trailheads/3/routes/osm-preview`);
  });
});

/**
 * The two case-file calls that are not one-liners.
 *
 * Everything else on the Moderation Centre's surface is a path, a verb and a
 * body the page tests already cover through a stubbed `api`. These two are
 * not: one has to build multipart with the field name the server's
 * `UploadFile = File(...)` parameter is called, and the other has to ask for
 * a Blob. A stubbed `api` would agree with either mistake.
 */
describe('case files', () => {
  const ADMIN = `${API_ORIGIN}/api/admin`;
  const last = () => sent[sent.length - 1];

  it('uploads as multipart under the field name the server reads', async () => {
    respond = async config => ({
      ...reply(config, 200),
      data: { file_token: 'cf_abc', width: 1200, height: 900, bytes: 40_000 },
    });
    const file = new File(['bytes'], 'evidence.png', { type: 'image/png' });

    expect(await api.uploadSupportFile(file))
      .toEqual({ file_token: 'cf_abc', width: 1200, height: 900, bytes: 40_000 });
    expect(last().method).toBe('post');
    expect(last().url).toBe(`${ADMIN}/support/files`);
    // FormData, not JSON: a serialised object would reach FastAPI as a body
    // it cannot read as a file at all, and the field has to be "file".
    const body = last().data;
    expect(body).toBeInstanceOf(FormData);
    expect((body as FormData).get('file')).toBe(file);
  });

  it('asks for the bytes as a Blob, by ref', async () => {
    const blob = new Blob(['bytes'], { type: 'image/png' });
    respond = async config => ({ ...reply(config, 200), data: blob });

    expect(await api.supportFileBlob('cf_abc')).toBe(blob);
    expect(last().method).toBe('get');
    expect(last().url).toBe(`${ADMIN}/support/files/cf_abc`);
    // The bytes are private, no-store and behind case.view, so they are
    // fetched with the session's Bearer header and handed to the page as a
    // Blob -- there is no URL an <img> could load.
    expect(last().responseType).toBe('blob');
  });

  it('encodes a ref so it stays one path segment', async () => {
    const blob = new Blob(['bytes']);
    respond = async config => ({ ...reply(config, 200), data: blob });
    await api.supportFileBlob('cf/../a b');
    expect(last().url).toBe(`${ADMIN}/support/files/cf%2F..%2Fa%20b`);
  });
});

describe('a server from before pages', () => {
  it('still fills the users and coins pages', async () => {
    const page = { page: 1, page_size: 8, q: '' };
    respond = async config => ({ ...reply(config, 200), data: [{ id: 1 }, { id: 2 }] });
    expect(await api.getUsers({ ...page, status: '' })).toMatchObject({ total: 2 });

    const coins = [{ coins: 5, verified: true }, { coins: 7, verified: false }];
    respond = async config => ({ ...reply(config, 200), data: { coins } });
    expect(await api.getCoins(page)).toMatchObject({ total: 2, in_wallets: 12, tampered: 1 });
  });
});

/**
 * `/api/admin/me` is how the panel learns what it may offer, and every page's
 * own test stubs `api` -- so a wrong path or verb here would show up nowhere
 * else until a real admin loaded the panel and lost every gated control.
 */
describe('adminMe', () => {
  it('reads the resolved role and permission list from /api/admin/me', async () => {
    const me: AdminMe = {
      email: 'admin@goyo.com',
      user_name: 'goyo_admin',
      admin_role: 'super_admin',
      role_label: 'Super Admin',
      permissions: ['case.view', 'roles.manage'],
    };
    respond = async config => ({ ...reply(config, 200), data: me });
    expect(await api.adminMe()).toEqual(me);
    expect(sent[sent.length - 1].url).toBe(`${API_ORIGIN}/api/admin/me`);
    expect(sent[sent.length - 1].method).toBe('get');
  });
});

/**
 * The two Support-inbox calls a stubbed `api` would agree with if they were
 * wrong.
 *
 * The rest of the case-conversation surface is a path, a verb and a body the
 * page tests cover through a stubbed `api`. These two are not: one builds a
 * path out of a traveller's address, which has to survive a "+" and a "#"
 * intact, and the other has to PATCH the conversation's own path rather than
 * the by-address path the pre-cases inbox used, and hand back whatever
 * envelope the server answers with.
 */
describe('support conversations', () => {
  const ADMIN = `${API_ORIGIN}/api/admin`;
  const last = () => sent[sent.length - 1];

  it('keeps an address with a "+" and a "#" in one path segment', async () => {
    respond = async config => ({
      ...reply(config, 200),
      data: { note: { id: 4, author_email: 'admin@goyo.com', text: 'called them', created_at: '2026-12-09T09:00:00' } },
    });

    const note = await api.addGeneralNote('ana+goyo#2@example.com', 'called them');
    // Unencoded, the "#" would make the rest of the address a fragment the
    // server never sees, and the route would be hit with a different (or no)
    // address; the "+" would reach it as a space.
    expect(last().method).toBe('post');
    expect(last().url).toBe(`${ADMIN}/support/notes/ana%2Bgoyo%232%40example.com`);
    expect(JSON.parse(last().data)).toEqual({ text: 'called them' });
    // Unwrapped from `{note}`, the way addCaseNote unwraps the same note.
    expect(note).toMatchObject({ id: 4, text: 'called them' });
  });

  it('patches a case conversation by id and answers with the whole view', async () => {
    const view = {
      conversation: {
        id: 12, ref: 'GC-000012', status: 'Resolved' as const, assignee_email: 'admin@goyo.com',
        created_at: '2026-12-01T09:00:00', resolved_at: '2026-12-09T09:00:00',
        party: 'reporter' as const, user_id: 7, user_name: 'ana', user_status: 'active',
      },
      case: null, messages: [], notes: [],
    };
    respond = async config => ({ ...reply(config, 200), data: view });

    expect(await api.updateConversation(12, { status: 'Resolved' })).toEqual(view);
    expect(last().method).toBe('patch');
    // The conversation's own path. The by-address path the pre-cases inbox
    // patched would resolve a traveller's general thread instead, leaving
    // the case conversation open while the page showed it resolved.
    expect(last().url).toBe(`${ADMIN}/support/conversations/12`);
    expect(JSON.parse(last().data)).toEqual({ status: 'Resolved' });
  });
});

/** The path is what says which of three things is done to a group, and the
 *  page's own test stubs `api`. */
describe('a reported group', () => {
  it('posts each action to its own path and answers with the group', async () => {
    const answer = {
      changed: true,
      group: { name: 'Group', photo_url: null, people: 3, closed: false, erased: false },
    };
    respond = async config => ({ ...reply(config, 200), data: answer });
    const body = { report_id: 12, reason: 'The name insults others.' };
    for (const action of ['reset-name', 'reset-photo', 'close'] as const) {
      expect(await api.moderateGroup(7, action, body)).toEqual(answer);
      expect(sent[sent.length - 1].method).toBe('post');
      expect(sent[sent.length - 1].url).toBe(`${API_ORIGIN}/api/admin/safety/groups/7/${action}`);
      expect(JSON.parse(sent[sent.length - 1].data)).toEqual(body);
    }
  });
});
