import { describe, expect, it } from 'vitest';
import { clampPage, lastPageOf } from './pager';

/**
 * Six list screens each worked out "how many pages is that?" inline, and the
 * expression is easy to get subtly wrong: a plain `Math.ceil(0 / 25)` is 0,
 * and page 0 is not a page any of them can show. These are the cases the ten
 * copies all had to agree on.
 */
describe('lastPageOf', () => {
  it('is 1 for an empty match, never 0', () => {
    // The screen still has a page 1 to print "No users to show" on.
    expect(lastPageOf(0, 25)).toBe(1);
  });

  it('rounds a part-full last page up', () => {
    expect(lastPageOf(26, 25)).toBe(2);
    expect(lastPageOf(49, 25)).toBe(2);
  });

  it('does not add an empty page to an exact fit', () => {
    expect(lastPageOf(50, 25)).toBe(2);
  });

  it('is 1 when everything fits on one page', () => {
    expect(lastPageOf(1, 25)).toBe(1);
    expect(lastPageOf(25, 25)).toBe(1);
  });
});

describe('clampPage', () => {
  it('leaves a page that exists alone', () => {
    expect(clampPage(2, 60, 25)).toBe(2);
  });

  it('pulls a page past the end back to the last real one', () => {
    // Resolving the last thread of the last page: the browser would otherwise
    // keep asking for page 3 of a match that now has two.
    expect(clampPage(3, 26, 25)).toBe(2);
  });

  it('pulls page 0 and below up to 1', () => {
    expect(clampPage(0, 60, 25)).toBe(1);
    expect(clampPage(-4, 60, 25)).toBe(1);
  });

  it('collapses to page 1 when the match empties out', () => {
    // Deleting the last account on the last page.
    expect(clampPage(7, 0, 25)).toBe(1);
  });
});
