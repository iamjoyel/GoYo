import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Locations } from './Locations';
import type { Place, PlaceHourEntry } from '../api';

const mocks = vi.hoisted(() => ({
  getPlaces: vi.fn(),
  getCategories: vi.fn(),
  getPlaceHours: vi.fn(),
  savePlaceHours: vi.fn(),
  updatePlace: vi.fn(),
  createPlace: vi.fn(),
  deletePlace: vi.fn(),
  reviewPlace: vi.fn(),
  uploadImage: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const place = (id: number, name: string): Place => ({
  id,
  latitude: 9.9,
  longitude: 76.2,
  place_name: name,
  image_url: null,
  description: 'A place',
  rating: 4,
  num_ratings: 10,
  status: 'approved',
  is_paid: false,
  opening_time: null,
  closing_time: null,
  is_24_hours: false,
  categories: [],
});

const FORT = place(1, 'Fort Kochi');
const BEACH = place(2, 'Cherai Beach');

/** A real schedule: open 09:00-17:00 every day. */
const week = (opens: string): PlaceHourEntry[] =>
  Array.from({ length: 7 }, (_, weekday) => ({
    weekday, opens, closes: '17:00', closed: false,
  }));

const hoursFor = (opens: string) => ({ hours: week(opens), last_admission_minutes: 30 });

beforeEach(() => {
  mocks.getPlaces.mockResolvedValue([FORT, BEACH]);
  mocks.getCategories.mockResolvedValue([]);
  mocks.getPlaceHours.mockResolvedValue(hoursFor('09:00'));
  mocks.savePlaceHours.mockImplementation((_id: number, data: unknown) =>
    Promise.resolve(data));
});

const openEditor = async (press: ReturnType<typeof userEvent.setup>, name: string) => {
  // Walk up to whatever container actually holds the row's controls, then
  // pick the edit button: the non-danger icon button. It carries no title or
  // aria-label of its own, which is a gap worth closing separately.
  let node: HTMLElement | null = await screen.findByText(name);
  while (node && node.querySelectorAll('button.icon-btn').length === 0) {
    node = node.parentElement;
  }
  const edit = node!.querySelector<HTMLElement>('button.icon-btn:not(.danger)');
  await press.click(edit!);
  return screen.findByRole('dialog');
};

const saveHoursButton = () => screen.queryByRole('button', { name: /save weekly hours/i });

/**
 * The destructive half. `emptyWeekHours()` is seven days of blank times with
 * `closed: false`, and saving that sends `opens: null, closes: null` for every
 * weekday -- "open, hours unknown" -- over whatever the place really had. A
 * failed load used to leave exactly that sitting in an enabled editor.
 */
describe('when the weekly hours cannot be loaded', () => {
  beforeEach(() => {
    mocks.getPlaceHours.mockRejectedValue(new Error('network down'));
  });

  it('offers nothing that could overwrite the real schedule', async () => {
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);

    expect(await screen.findByText(/could not be loaded|failed to load/i)).toBeInTheDocument();
    expect(saveHoursButton()).not.toBeInTheDocument();
  });

  it('never calls savePlaceHours', async () => {
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);
    await screen.findByText(/could not be loaded|failed to load/i);

    expect(mocks.savePlaceHours).not.toHaveBeenCalled();
  });

  it('comes back when the retry succeeds', async () => {
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);
    await screen.findByText(/could not be loaded|failed to load/i);

    mocks.getPlaceHours.mockResolvedValue(hoursFor('09:00'));
    await press.click(screen.getByRole('button', { name: /try again/i }));

    await waitFor(() => expect(saveHoursButton()).toBeInTheDocument());
  });
});

describe('when the hours load normally', () => {
  it('shows the editor and can save', async () => {
    // So the suite above cannot pass simply by rendering nothing.
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);

    await waitFor(() => expect(saveHoursButton()).toBeInTheDocument());
    await press.click(saveHoursButton()!);

    await waitFor(() => expect(mocks.savePlaceHours).toHaveBeenCalledTimes(1));
    const [id, body] = mocks.savePlaceHours.mock.calls[0];
    expect(id).toBe(FORT.id);
    expect((body as { hours: PlaceHourEntry[] }).hours[0].opens).toBe('09:00');
  });
});

/**
 * The second half of the finding: a late answer for one place landing in
 * another's editor, and then being saved against it.
 */
describe('opening a second place before the first answers', () => {
  it('keeps the second place’s hours, and saves those', async () => {
    let releaseFort: (v: unknown) => void = () => {};
    mocks.getPlaceHours.mockImplementation((id: number) => {
      if (id === FORT.id) return new Promise(resolve => { releaseFort = resolve; });
      return Promise.resolve(hoursFor('11:00'));
    });

    const press = userEvent.setup();
    render(<Locations />);

    await openEditor(press, FORT.place_name);           // held open
    await press.keyboard('{Escape}');
    await openEditor(press, BEACH.place_name);          // resolves at 11:00
    await waitFor(() => expect(saveHoursButton()).toBeInTheDocument());

    releaseFort(hoursFor('09:00'));                     // Fort answers late

    // Beach's editor must still hold Beach's hours.
    await waitFor(() => expect(screen.getAllByDisplayValue('11:00').length).toBeGreaterThan(0));
    expect(screen.queryByDisplayValue('09:00')).not.toBeInTheDocument();

    await press.click(saveHoursButton()!);
    await waitFor(() => expect(mocks.savePlaceHours).toHaveBeenCalled());
    const [id, body] = mocks.savePlaceHours.mock.calls[0];
    expect(id).toBe(BEACH.id);
    expect((body as { hours: PlaceHourEntry[] }).hours[0].opens).toBe('11:00');
  });
});
