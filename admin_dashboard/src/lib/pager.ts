/**
 * How a list screen works out which pages its match actually has.
 *
 * Six screens each wrote this inline -- ten copies of
 * `Math.max(1, Math.ceil(total / pageSize))` -- and the arithmetic has two
 * edge cases every one of them had to get right: an empty match still has a
 * page 1 to print "No users to show" on, and a page the match no longer
 * reaches has to come back rather than leave the browser asking the server
 * for rows that cannot exist.
 *
 * The server does the paging; these are only for deciding what to ask it for
 * next, and for the "Page 2 of 7" label.
 */

/** The highest page number a match of `total` rows has. Never 0. */
export const lastPageOf = (total: number, pageSize: number) =>
  Math.max(1, Math.ceil(total / pageSize));

/**
 * `page` brought inside the pages that `total` rows actually have.
 *
 * Raises a page below 1 as well as lowering one past the end, so a caller
 * stepping backwards (`clampPage(page - 1, ...)`) needs no guard of its own.
 */
export const clampPage = (page: number, total: number, pageSize: number) =>
  Math.min(Math.max(1, page), lastPageOf(total, pageSize));
