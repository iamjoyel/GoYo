/**
 * Shared setup for every test file.
 *
 * Importing the vitest entry point of jest-dom both registers the matchers
 * and augments vitest's `expect` type, which is what lets `toBeDisabled()`
 * type-check without turning on global test APIs.
 */
import '@testing-library/jest-dom/vitest';
import { cleanup, configure } from '@testing-library/react';
import { afterEach, beforeEach } from 'vitest';

/*
 * RTL waits one second by default, and several of these tests legitimately
 * need longer on a loaded machine: the Feedback filter test types six
 * characters through user-event, waits out a 300 ms debounce and only then
 * asserts on the request, which measures about 2.6 s end to end. One run
 * immediately after `npm ci` failed on exactly that kind of timing, and a
 * suite that is meant to be a safety net cannot be the thing that cries wolf.
 *
 * Raising the ceiling costs nothing when a test passes -- it only ever delays
 * a failure that was going to happen anyway.
 *
 * Raised again to 15 s after measuring real conditions: with several builds
 * sharing this machine, main's OWN suite failed 11 tests at the 5 s ceiling.
 * jsdom and user-event are CPU-bound and vitest runs files in parallel, so
 * every file crawls when the cores are busy. The tests were not wrong; the
 * budget was.
 */
configure({ asyncUtilTimeout: 10000 });

// jsdom keeps one window -- and therefore one localStorage -- for a whole
// file, so without this a test that signs in decides what the next one sees.
// The admin session lives in localStorage, so that is not hypothetical.
beforeEach(() => {
  localStorage.clear();
});

afterEach(() => {
  // Explicit because `globals` is off: RTL only auto-cleans when it can see
  // a global afterEach. Without it, mounted trees pile up across tests and
  // queries start finding the previous test's DOM.
  cleanup();
  localStorage.clear();
});
