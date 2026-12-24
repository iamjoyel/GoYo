import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { dayOf, serverTime, timeAgo, waited, waitedADay } from './time';

/*
 * A bare timestamp from the server is UTC, wherever this runs. Checked as an
 * instant: under TZ=UTC, where CI runs, both readings print alike.
 */
describe('a time from the server', () => {
  beforeEach(() => { vi.useFakeTimers(); vi.setSystemTime('2026-12-24T12:00:00Z'); });
  afterEach(() => { vi.useRealTimers(); });

  it('reads a bare one as UTC and believes one that names its zone', () => {
    const spy = (iso: string) => serverTime(iso).toISOString();
    expect(spy('2026-12-24T04:10:00.123456')).toBe('2026-12-24T04:10:00.123Z');
    expect(spy('2026-12-24T09:40:00+05:30')).toBe('2026-12-24T04:10:00.000Z');
    expect(spy('2026-12-24T04:10:00Z')).toBe('2026-12-24T04:10:00.000Z');
    // A bare one gets its zone added, which is what holds outside UTC.
    const seen: unknown[] = [];
    vi.stubGlobal('Date', class extends Date {
      constructor(value: string) { super(value); seen.push(value); }
    });
    serverTime('2026-12-24T04:10:00');
    vi.unstubAllGlobals();
    expect(seen).toEqual(['2026-12-24T04:10:00Z']);
  });

  it('says how long ago, and how long something has waited', () => {
    expect(timeAgo('2026-12-24T11:59:40')).toBe('just now');
    expect(timeAgo('2026-12-24T11:20:00')).toBe('40m ago');
    expect(timeAgo('2026-12-22T11:00:00')).toBe('2d ago');
    expect(waited('2026-12-24T07:00:00Z')).toBe('5h');
    expect(waited(null)).toBe('');
    expect(timeAgo(null)).toBe('\u2014');
    expect(timeAgo('nonsense')).toBe('nonsense');
  });

  it('marks a wait at a whole day and not before', () => {
    expect(waitedADay('2026-12-23T12:01:00')).toBe(false);
    expect(waitedADay('2026-12-23T12:00:00')).toBe(true);
    expect(waitedADay(null)).toBe(false);
  });

  it('names today and yesterday', () => {
    expect(dayOf('2026-12-24T11:00:00')).toBe('Today');
    expect(dayOf('2026-12-23T11:00:00')).toBe('Yesterday');
    expect(dayOf('nonsense')).toBe('');
  });
});
