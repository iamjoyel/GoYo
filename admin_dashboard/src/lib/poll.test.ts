import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { pollWhileVisible } from './poll';

let hidden = false;
const setHidden = (v: boolean) => {
  hidden = v;
  document.dispatchEvent(new Event('visibilitychange'));
};

beforeEach(() => {
  hidden = false;
  vi.useFakeTimers();
  vi.spyOn(document, 'hidden', 'get').mockImplementation(() => hidden);
});
afterEach(() => { vi.useRealTimers(); vi.restoreAllMocks(); });

it('refreshes on a timer, pauses while hidden and catches up on return', () => {
  const load = vi.fn();
  const stop = pollWhileVisible(load, 1000);
  expect(load).toHaveBeenCalledTimes(1);
  vi.advanceTimersByTime(2000);
  expect(load).toHaveBeenCalledTimes(3);

  setHidden(true);
  vi.advanceTimersByTime(10000);
  expect(load).toHaveBeenCalledTimes(3);

  setHidden(false);
  expect(load).toHaveBeenCalledTimes(4);

  stop();
  vi.advanceTimersByTime(5000);
  setHidden(false);
  expect(load).toHaveBeenCalledTimes(4);
});
