import { describe, expect, it } from 'vitest';
import { checkReleaseApiOrigin } from './releaseOrigin';

// vite.config.ts runs this on every production build. A release bundle built
// without the origin silently talked to http://localhost:8000 on the admin's
// own machine (admin audit D1), so anything but the live API must stop the build.
describe('checkReleaseApiOrigin', () => {
  it('accepts the live API origin', () => {
    expect(checkReleaseApiOrigin('https://api.goyonders.com')).toBe('https://api.goyonders.com');
  });

  it.each([
    [undefined, /not set/],
    ['', /not set/],
    ['   ', /not set/],
    ['api.goyonders.com', /not a URL/],
    ['http://api.goyonders.com', /https/],
    ['http://localhost:8000', /https/],
    ['https://api.goyonders.com/', /bare origin/],
    ['https://api.goyonders.com/api', /bare origin/],
    ['https://api.goyonders.com:8443', /not an allowed/],
    ['https://api.goyonders.com.evil.example', /not an allowed/],
    ['https://staging.goyonders.com', /not an allowed/],
  ])('refuses %j', (value, message) => {
    expect(() => checkReleaseApiOrigin(value)).toThrow(message);
  });
});
