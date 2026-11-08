/**
 * Shared setup for every test file.
 *
 * Importing the vitest entry point of jest-dom both registers the matchers
 * and augments vitest's `expect` type, which is what lets `toBeDisabled()`
 * type-check without turning on global test APIs.
 */
import '@testing-library/jest-dom/vitest';
import { cleanup } from '@testing-library/react';
import { afterEach, beforeEach } from 'vitest';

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
