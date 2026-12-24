import { readFileSync } from 'node:fs'
import { afterEach, describe, expect, it, vi } from 'vitest'
import worker, { API_ORIGIN } from './index.js'

const TOKEN = 'Ab3_-Ab3_-Ab3_-x'

function stubUpstream(response = new Response('<html>ok</html>', {
  status: 200,
  headers: {
    'content-type': 'text/html; charset=utf-8',
    'content-security-policy': "default-src 'none'",
    'cache-control': 'public, max-age=300',
  },
})) {
  const fetch = vi.fn(async () => response)
  vi.stubGlobal('fetch', fetch)
  return fetch
}

afterEach(() => vi.unstubAllGlobals())

describe('share proxy worker', () => {
  it('forwards a share page to the API with only safe headers', async () => {
    const fetch = stubUpstream()
    const res = await worker.fetch(new Request(`https://goyonders.com/p/${TOKEN}?stay=1`, {
      headers: {
        'user-agent': 'WhatsApp/2.23.20.0',
        accept: 'text/html',
        cookie: 'session=secret',
        authorization: 'Bearer secret',
      },
    }))
    expect(fetch).toHaveBeenCalledTimes(1)
    const [url, init] = fetch.mock.calls[0]
    expect(url).toBe(`${API_ORIGIN}/p/${TOKEN}?stay=1`)
    expect(init.method).toBe('GET')
    expect(init.redirect).toBe('manual')
    const sent = new Headers(init.headers)
    expect(sent.get('user-agent')).toBe('WhatsApp/2.23.20.0')
    expect(sent.get('accept')).toBe('text/html')
    expect(sent.has('cookie')).toBe(false)
    expect(sent.has('authorization')).toBe(false)
    expect(res.status).toBe(200)
    expect(res.headers.get('content-security-policy')).toBe("default-src 'none'")
    expect(res.headers.get('cache-control')).toBe('public, max-age=300')
    expect(await res.text()).toBe('<html>ok</html>')
  })

  it('passes the API status through, so a missing spot stays a 404', async () => {
    stubUpstream(new Response('gone', { status: 404 }))
    const res = await worker.fetch(new Request(`https://goyonders.com/p/${TOKEN}`))
    expect(res.status).toBe(404)
  })

  it('forwards both .well-known files and HEAD requests', async () => {
    const fetch = stubUpstream(new Response('[]', { status: 200 }))
    for (const path of ['/.well-known/assetlinks.json', '/.well-known/apple-app-site-association']) {
      await worker.fetch(new Request(`https://goyonders.com${path}`, { method: 'HEAD' }))
      expect(fetch.mock.calls.at(-1)[0]).toBe(`${API_ORIGIN}${path}`)
      expect(fetch.mock.calls.at(-1)[1].method).toBe('HEAD')
    }
  })

  it('forwards a truncated token, so the API can show its branded 404 page', async () => {
    const fetch = stubUpstream(new Response('<html>gone</html>', { status: 404 }))
    const res = await worker.fetch(new Request('https://goyonders.com/p/cj7wsnc_0W67m8'))
    expect(fetch.mock.calls[0][0]).toBe(`${API_ORIGIN}/p/cj7wsnc_0W67m8`)
    expect(res.status).toBe(404)
  })

  it('forwards a link to a trip in the same way, whole or cut short', async () => {
    const fetch = stubUpstream()
    for (const token of ['Ab3_-Ab3_-Ab3_-Ab3_-xy', 'Ab3_-Ab3']) {
      await worker.fetch(new Request(`https://goyonders.com/t/${token}?utm=1`, {
        headers: { cookie: 'session=secret' },
      }))
      const [url, init] = fetch.mock.calls.at(-1)
      expect(url).toBe(`${API_ORIGIN}/t/${token}?utm=1`)
      expect(new Headers(init.headers).has('cookie')).toBe(false)
    }
  })

  it('is asked for every path it answers', () => {
    // Without its line there, a path is looked for among the site's own files.
    const config = readFileSync(new URL('../wrangler.jsonc', import.meta.url), 'utf8')
    const first = config.slice(config.indexOf('"run_worker_first"'))
    for (const path of ['/p/*', '/t/*', '/.well-known/assetlinks.json',
      '/.well-known/apple-app-site-association']) {
      expect(first, path).toContain(`"${path}"`)
    }
  })

  it('refuses other methods without calling the API', async () => {
    const fetch = stubUpstream()
    const res = await worker.fetch(new Request(`https://goyonders.com/p/${TOKEN}`, { method: 'POST', body: 'x' }))
    expect(res.status).toBe(405)
    expect(res.headers.get('allow')).toBe('GET, HEAD')
    expect(fetch).not.toHaveBeenCalled()
  })

  it('never proxies any other path', async () => {
    const fetch = stubUpstream()
    for (const path of [`/p/${TOKEN}/x`, '/p/', `/t/${TOKEN}/x`, '/t/', '/terms', '/api/app/places', '/.well-known/other', '/']) {
      const res = await worker.fetch(new Request(`https://goyonders.com${path}`))
      expect(res.status, path).toBe(404)
    }
    expect(fetch).not.toHaveBeenCalled()
  })
})
