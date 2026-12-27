import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Locations } from './Locations';
import type { Place, PlaceHourEntry } from '../api';

const mocks = vi.hoisted(() => ({
  getPlaces: vi.fn(),
  getCategories: vi.fn(),
  deleteCategory: vi.fn(),
  createCategory: vi.fn(),
  updateCategory: vi.fn(),
  getPlaceHours: vi.fn(),
  savePlaceHours: vi.fn(),
  updatePlace: vi.fn(),
  createPlace: vi.fn(),
  deletePlace: vi.fn(),
  reviewPlace: vi.fn(),
  uploadImage: vi.fn(),
  getTrailheads: vi.fn(),
  getVisitPhotos: vi.fn(),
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
  mocks.getTrailheads.mockResolvedValue([]);
  mocks.getVisitPhotos.mockResolvedValue([]);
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

/**
 * Coordinates are stored at seven decimal places (~1.1 cm). They used to be
 * rounded to four on the way in, about 11 m, which is enough to move a
 * doorway into the middle of the road.
 */
describe('coordinate precision', () => {
  const at = (id: number, name: string, lat: number, lon: number): Place =>
    ({ ...place(id, name), latitude: lat, longitude: lon });

  it('shows a precise coordinate in full', async () => {
    mocks.getPlaces.mockResolvedValue([at(9, 'Precise spot', 55.9444321, -3.1883749)]);
    render(<Locations />);

    await screen.findByText('Precise spot');
    // The row appends the description to the same node, so match on the
    // rendered text rather than a whole-element equality.
    expect(document.body.textContent).toContain('55.9444321, -3.1883749');
  });

  it('still reads as a coordinate for a place saved before seven decimals', async () => {
    // Four decimals is the floor, so an older row keeps its shape instead of
    // collapsing to "55.94" -- and is not padded to 55.9444000 either, which
    // would claim precision the row does not have.
    mocks.getPlaces.mockResolvedValue([
      at(10, 'Legacy spot', 55.9444, -3.1999),
      at(11, 'Round spot', 55.5, -3),
    ]);
    render(<Locations />);

    await screen.findByText('Legacy spot');
    expect(document.body.textContent).toContain('55.9444, -3.1999');
    expect(document.body.textContent).toContain('55.5000, -3.0000');
    expect(document.body.textContent).not.toContain('55.9444000');
  });

  it('lets the form step to seven decimals', async () => {
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);

    const lat = screen.getByPlaceholderText('55.9444321');
    const lon = screen.getByPlaceholderText('-3.1883749');
    // At 0.0001 the browser marked every precise value :invalid and the
    // spinner snapped a pin back onto an 11 m grid.
    expect(lat).toHaveAttribute('step', '0.0000001');
    expect(lon).toHaveAttribute('step', '0.0000001');
  });

  it('sends what was typed, to the last decimal', async () => {
    mocks.updatePlace.mockResolvedValue(at(1, FORT.place_name, 55.9444321, -3.1883749));
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);

    const lat = screen.getByPlaceholderText('55.9444321');
    const lon = screen.getByPlaceholderText('-3.1883749');
    await press.clear(lat);
    await press.type(lat, '55.9444321');
    await press.clear(lon);
    await press.type(lon, '-3.1883749');
    await press.click(screen.getByRole('button', { name: /save location/i }));

    await waitFor(() => expect(mocks.updatePlace).toHaveBeenCalled());
    const [, payload] = mocks.updatePlace.mock.calls[0];
    expect((payload as { latitude: number }).latitude).toBe(55.9444321);
    expect((payload as { longitude: number }).longitude).toBe(-3.1883749);
  });
});

/**
 * The switch for a spot's Trailhead card. It only decides whether the card
 * shows: the spot's own coordinates, and so check-in, never move with it.
 */
describe('Enable trailheads', () => {
  const box = () => screen.getByRole('checkbox', { name: /enable trailheads/i });
  const sent = (mock: typeof mocks.updatePlace) =>
    (mock.mock.calls[0][mock.mock.calls[0].length - 1] as { trailheads_enabled?: boolean }).trailheads_enabled;

  it('is off for a place without the field, and loads no trailheads', async () => {
    // FORT predates the field. Asking for trailheads here would be a request
    // per spot opened for a card that is switched off.
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);

    expect(box()).not.toBeChecked();
    expect(screen.queryByRole('heading', { name: /^trailheads$/i })).not.toBeInTheDocument();
    expect(mocks.getTrailheads).not.toHaveBeenCalled();
  });

  it('sends trailheads_enabled: true once ticked and saved', async () => {
    mocks.updatePlace.mockResolvedValue({ ...FORT, trailheads_enabled: true });
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);

    await press.click(box());
    await press.click(screen.getByRole('button', { name: /save location/i }));

    await waitFor(() => expect(mocks.updatePlace).toHaveBeenCalled());
    expect(mocks.updatePlace.mock.calls[0][0]).toBe(FORT.id);
    expect(sent(mocks.updatePlace)).toBe(true);
  });

  it('shows a place that has it on, and sends false when unticked', async () => {
    mocks.getPlaces.mockResolvedValue([{ ...FORT, trailheads_enabled: true }, BEACH]);
    mocks.updatePlace.mockResolvedValue(FORT);
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);

    expect(box()).toBeChecked();
    await press.click(box());
    await press.click(screen.getByRole('button', { name: /save location/i }));

    await waitFor(() => expect(mocks.updatePlace).toHaveBeenCalled());
    expect(sent(mocks.updatePlace)).toBe(false);
  });

  it('starts off for a new spot, even after editing one that had it on', async () => {
    mocks.getPlaces.mockResolvedValue([{ ...FORT, trailheads_enabled: true }, BEACH]);
    mocks.createPlace.mockResolvedValue({ ...FORT, id: 99 });
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);
    await press.keyboard('{Escape}');

    await press.click(screen.getByRole('button', { name: /add location/i }));
    expect(box()).not.toBeChecked();

    await press.type(screen.getByPlaceholderText('e.g. Edinburgh Castle'), 'New hill');
    await press.type(screen.getByPlaceholderText('55.9444321'), '55.95');
    await press.type(screen.getByPlaceholderText('-3.1883749'), '-3.16');
    await press.click(screen.getByRole('button', { name: /save location/i }));

    await waitFor(() => expect(mocks.createPlace).toHaveBeenCalled());
    expect(sent(mocks.createPlace)).toBe(false);
  });

  it('shows the trailheads of a saved spot that has it on', async () => {
    mocks.getPlaces.mockResolvedValue([{ ...FORT, trailheads_enabled: true }, BEACH]);
    const press = userEvent.setup();
    render(<Locations />);
    await openEditor(press, FORT.place_name);

    expect(await screen.findByRole('heading', { name: /^trailheads$/i })).toBeInTheDocument();
    await waitFor(() => expect(mocks.getTrailheads).toHaveBeenCalledWith(FORT.id));
    expect(await screen.findByText(/no trailheads yet/i)).toBeInTheDocument();
  });

  it('asks for a new spot to be saved before it takes trailheads', async () => {
    const press = userEvent.setup();
    render(<Locations />);
    await screen.findByText(FORT.place_name);
    await press.click(screen.getByRole('button', { name: /add location/i }));

    await press.click(box());

    expect(screen.getByText('Save the spot first to add trailheads')).toBeInTheDocument();
    expect(screen.queryByRole('heading', { name: /^trailheads$/i })).not.toBeInTheDocument();
    expect(mocks.getTrailheads).not.toHaveBeenCalled();
  });
});

describe('the list', () => {
  it('shows small photos, loaded on scroll, and falls back to the original', async () => {
    mocks.getPlaces.mockResolvedValue([{ ...FORT, image_url: '/uploads/a.jpg' }]);
    render(<Locations />);
    const photo = await screen.findByAltText(FORT.place_name);
    expect(photo).toHaveAttribute('src', expect.stringMatching(/\/uploads\/a_th\.webp$/));
    expect(photo).toHaveAttribute('loading', 'lazy');

    fireEvent.error(photo);
    expect(photo).toHaveAttribute('src', expect.stringMatching(/\/uploads\/a\.jpg$/));
  });

  it('comes in pages, and a search covers all of them', async () => {
    const many = Array.from({ length: 30 }, (_, i) => place(i + 1, `Spot ${i + 1}`));
    mocks.getPlaces.mockResolvedValue(many);
    const press = userEvent.setup();
    render(<Locations />);
    await screen.findByText('Spot 25');
    expect(screen.queryByText('Spot 26')).not.toBeInTheDocument();

    await press.click(screen.getByRole('button', { name: 'Next' }));
    expect(screen.getByText('Spot 26')).toBeInTheDocument();

    await press.type(screen.getByPlaceholderText(/search locations/i), 'Spot 7');
    expect(screen.getByText('Spot 7')).toBeInTheDocument();
  });

  it('updates the approved spot without loading every spot again', async () => {
    const pending = { ...FORT, status: 'pending' as const };
    mocks.getPlaces.mockResolvedValue([pending, BEACH]);
    mocks.reviewPlace.mockResolvedValue(FORT);
    const press = userEvent.setup();
    render(<Locations />);
    await press.click(await screen.findByRole('button', { name: /approve/i }));

    await waitFor(() => expect(screen.queryByText(/pending review/i)).not.toBeInTheDocument());
    expect(screen.getByText(FORT.place_name)).toBeInTheDocument();
    expect(mocks.getPlaces).toHaveBeenCalledTimes(1);
  });
});

/**
 * Filtering the list by category.
 *
 * The page holds every place in memory and filters in the browser, so this
 * narrows the same `visible` set the search already feeds: the Pending review
 * panel, the Locations list, its count and its pagination all follow it.
 */
describe('filtering by category', () => {
  const BEACHES = { id: 10, name: 'Beaches', icon_name: 'waves' };
  const FORTS = { id: 11, name: 'Forts', icon_name: 'castle' };

  const inCategories = (p: Place, ...cats: typeof BEACHES[]): Place =>
    ({ ...p, categories: cats });

  const CHERAI = inCategories(place(1, 'Cherai Beach'), BEACHES);
  const VARKALA = inCategories(place(2, 'Varkala Beach'), BEACHES);
  const BEKAL = inCategories(place(3, 'Bekal Fort'), FORTS);
  // Two categories: counted under each, which is what "what is in this
  // category" means.
  const BOTH = inCategories(place(4, 'Fort Beach'), BEACHES, FORTS);
  const UNSORTED = place(5, 'Nothing filed yet');

  const categoryPicker = () => screen.getByLabelText(/filter by category/i);
  const rowNames = () =>
    // The first text node only: .title also carries the rating badge.
    [...document.querySelectorAll('.list-row .title')]
      .map(e => e.firstChild?.textContent?.trim());

  beforeEach(() => {
    mocks.getPlaces.mockResolvedValue([CHERAI, VARKALA, BEKAL, BOTH, UNSORTED]);
    mocks.getCategories.mockResolvedValue([BEACHES, FORTS]);
  });

  it('shows only the places in the chosen category', async () => {
    render(<Locations />);
    await screen.findByText('Cherai Beach');

    fireEvent.change(categoryPicker(), { target: { value: String(BEACHES.id) } });

    expect(rowNames()).toEqual(['Cherai Beach', 'Varkala Beach', 'Fort Beach']);
    expect(screen.queryByText('Bekal Fort')).not.toBeInTheDocument();
    expect(screen.queryByText('Nothing filed yet')).not.toBeInTheDocument();
  });

  it('counts a place in two categories under each of them', async () => {
    render(<Locations />);
    await screen.findByText('Cherai Beach');

    fireEvent.change(categoryPicker(), { target: { value: String(FORTS.id) } });

    expect(rowNames()).toEqual(['Bekal Fort', 'Fort Beach']);
  });

  it('can single out the places with no category at all', async () => {
    // The ones an admin most needs to find; nothing else on the page
    // surfaces them.
    render(<Locations />);
    await screen.findByText('Cherai Beach');

    fireEvent.change(categoryPicker(), { target: { value: 'none' } });

    expect(rowNames()).toEqual(['Nothing filed yet']);
  });

  it('says how many each option will show', async () => {
    render(<Locations />);
    await screen.findByText('Cherai Beach');

    const labels = [...categoryPicker().querySelectorAll('option')]
      .map(o => o.textContent);
    expect(labels).toEqual([
      'All categories', 'No category (1)', 'Beaches (3)', 'Forts (2)',
    ]);
  });

  it('counts against the current search, so the number is what you get', async () => {
    render(<Locations />);
    await screen.findByText('Cherai Beach');

    fireEvent.change(screen.getByPlaceholderText(/search locations/i),
      { target: { value: 'Varkala' } });

    // One Beach matches the search, so the option must not still promise 3.
    const labels = [...categoryPicker().querySelectorAll('option')]
      .map(o => o.textContent);
    expect(labels).toContain('Beaches (1)');
    expect(labels).toContain('Forts (0)');
  });

  it('counts the heading and the list together', async () => {
    render(<Locations />);
    await screen.findByText('Cherai Beach');

    fireEvent.change(categoryPicker(), { target: { value: String(FORTS.id) } });

    expect(screen.getByRole('heading', { name: /locations \(2\)/i })).toBeInTheDocument();
  });

  it('narrows the pending submissions too', async () => {
    const waiting = { ...inCategories(place(6, 'A beach awaiting review'), BEACHES),
                      status: 'pending' as const };
    mocks.getPlaces.mockResolvedValue([waiting, BEKAL]);
    render(<Locations />);
    await screen.findByText('A beach awaiting review');

    fireEvent.change(categoryPicker(), { target: { value: String(FORTS.id) } });

    expect(screen.queryByText('A beach awaiting review')).not.toBeInTheDocument();
    expect(screen.getByText('Bekal Fort')).toBeInTheDocument();
  });

  it('says which filter emptied the list', async () => {
    mocks.getPlaces.mockResolvedValue([UNSORTED]);
    render(<Locations />);
    await screen.findByText('Nothing filed yet');

    fireEvent.change(categoryPicker(), { target: { value: String(BEACHES.id) } });

    // Not "No locations match your search" when nothing was searched for.
    expect(screen.getByText('No locations in this category.')).toBeInTheDocument();
  });

  it('says so when the category list itself failed to load', async () => {
    mocks.getCategories.mockRejectedValue(new Error('network down'));
    render(<Locations />);
    await screen.findByText('Cherai Beach');

    await waitFor(() => expect(
      [...categoryPicker().querySelectorAll('option')].map(o => o.textContent),
    ).toContain('All categories (list unavailable)'));
  });
});

describe('deleting the category being filtered by', () => {
  const BEACHES = { id: 10, name: 'Beaches', icon_name: 'waves' };
  const FORTS = { id: 11, name: 'Forts', icon_name: 'castle' };
  const CHERAI = { ...place(1, 'Cherai Beach'), categories: [BEACHES] };
  const BEKAL = { ...place(2, 'Bekal Fort'), categories: [FORTS] };

  it('falls back to all categories instead of emptying the list', async () => {
    // The category manager lives on this same page, so the filter can name a
    // category that no longer exists. Holding the dead id would show "No
    // locations in this category." over a full database, with the picker
    // showing nothing selected because it has no matching option.
    const press = userEvent.setup();
    mocks.getPlaces.mockResolvedValue([CHERAI, BEKAL]);
    mocks.getCategories.mockResolvedValue([BEACHES, FORTS]);
    mocks.deleteCategory.mockResolvedValue({ unlinked_places: 1 });
    render(<Locations />);
    await screen.findByText('Cherai Beach');

    const picker = screen.getByLabelText(/filter by category/i);
    fireEvent.change(picker, { target: { value: String(BEACHES.id) } });
    expect(screen.queryByText('Bekal Fort')).not.toBeInTheDocument();

    // Beaches goes, and both lists come back without it.
    mocks.getCategories.mockResolvedValue([FORTS]);
    mocks.getPlaces.mockResolvedValue([{ ...CHERAI, categories: [] }, BEKAL]);
    await press.click(screen.getByRole('button', { name: /manage categories/i }));
    // Two categories means two delete buttons: take the one in the
    // Beaches row, found by its name field.
    const nameField = await screen.findByDisplayValue('Beaches');
    let row: HTMLElement | null = nameField as HTMLElement;
    while (row && !row.querySelector('[title="Delete category"]')) {
      row = row.parentElement;
    }
    await press.click(row!.querySelector<HTMLElement>('[title="Delete category"]')!);
    await press.click(await screen.findByRole('button', { name: /^delete$/i }));

    await waitFor(() => expect(mocks.deleteCategory).toHaveBeenCalledWith(BEACHES.id));
    // Everything is listed again, and the picker says so.
    await waitFor(() =>
      expect(screen.getByText('Bekal Fort')).toBeInTheDocument());
    expect(screen.getByText('Cherai Beach')).toBeInTheDocument();
    expect((screen.getByLabelText(/filter by category/i) as HTMLSelectElement).value).toBe('');
  });
});


describe('the wide-area check-in flag', () => {
  // The ring used to be decided by a list of category NAMES in the backend,
  // which is how "Mountain peak" ended up on the 150 m ring: the list said
  // "Mountain". It is a flag on the category row now, and this page is where
  // it is set, so what matters here is that the panel reads it and writes it
  // without ever flipping it by accident.
  const BEACHES = { id: 10, name: 'Beaches', icon_name: 'waves', large_area: true };
  const CAFES = { id: 11, name: 'Cafes', icon_name: 'coffee', large_area: false };

  const openManager = async (press: ReturnType<typeof userEvent.setup>) => {
    render(<Locations />);
    await screen.findByText('Fort Kochi');
    await press.click(screen.getByRole('button', { name: /manage categories/i }));
  };

  /** The row holding that name field, and its own wide-area checkbox. */
  const rowFor = async (name: string) => {
    let row: HTMLElement | null = await screen.findByDisplayValue(name);
    while (row && !row.querySelector('input[type="checkbox"]')) {
      row = row.parentElement;
    }
    return {
      row: row!,
      box: row!.querySelector<HTMLInputElement>('input[type="checkbox"]')!,
      save: row!.querySelector<HTMLButtonElement>('[title="Save changes"]')!,
    };
  };

  beforeEach(() => {
    mocks.getCategories.mockResolvedValue([BEACHES, CAFES]);
    mocks.createCategory.mockResolvedValue(CAFES);
    mocks.updateCategory.mockResolvedValue(CAFES);
  });

  it('shows each category as the server has it', async () => {
    const press = userEvent.setup();
    await openManager(press);

    expect((await rowFor('Beaches')).box.checked).toBe(true);
    expect((await rowFor('Cafes')).box.checked).toBe(false);
  });

  it('a category the server never decided about reads as narrow', async () => {
    // large_area is nullable on the server -- "never decided" -- and the
    // checkbox has to show something. Narrow, which is what the ring does.
    mocks.getCategories.mockResolvedValue([{ id: 12, name: 'Undecided', icon_name: 'pin' }]);
    const press = userEvent.setup();
    await openManager(press);

    const { box, save } = await rowFor('Undecided');
    expect(box.checked).toBe(false);
    // And it is not dirty, so nothing is written until an admin says so.
    expect(save.disabled).toBe(true);
  });

  it('ticking the box is a change, and saving sends it', async () => {
    const press = userEvent.setup();
    await openManager(press);

    const { box, save } = await rowFor('Cafes');
    expect(save.disabled).toBe(true);
    await press.click(box);
    expect(save.disabled).toBe(false);
    await press.click(save);

    await waitFor(() => expect(mocks.updateCategory).toHaveBeenCalledWith(
      CAFES.id, expect.objectContaining({ large_area: true })));
  });

  it('renaming a wide category keeps it wide', async () => {
    // Exactly the move that broke the old rule, now harmless: the name
    // changes and the flag that decides the ring rides along untouched.
    const press = userEvent.setup();
    await openManager(press);

    const { row, save } = await rowFor('Beaches');
    const nameField = row.querySelector<HTMLInputElement>('input.input')!;
    await press.clear(nameField);
    await press.type(nameField, 'Coastline');
    await press.click(save);

    await waitFor(() => expect(mocks.updateCategory).toHaveBeenCalledWith(
      BEACHES.id, expect.objectContaining({ name: 'Coastline', large_area: true })));
  });

  it('a new category can be created wide', async () => {
    const press = userEvent.setup();
    await openManager(press);

    await press.type(screen.getByPlaceholderText(/name \(e\.g\. museum\)/i), 'Glacier');
    await press.click(screen.getByRole('checkbox', { name: /check in from 200 m/i }));
    await press.click(screen.getByRole('button', { name: /^add$/i }));

    await waitFor(() => expect(mocks.createCategory).toHaveBeenCalledWith(
      expect.objectContaining({ name: 'Glacier', large_area: true })));
  });

  it('a new category is narrow by default', async () => {
    const press = userEvent.setup();
    await openManager(press);

    await press.type(screen.getByPlaceholderText(/name \(e\.g\. museum\)/i), 'Kiosk');
    await press.click(screen.getByRole('button', { name: /^add$/i }));

    await waitFor(() => expect(mocks.createCategory).toHaveBeenCalledWith(
      expect.objectContaining({ name: 'Kiosk', large_area: false })));
  });

  it("each row's checkbox says which category it is for", async () => {
    // Every row's visible label reads the same, so the accessible name has
    // to carry the category or a screen reader announces ten identical
    // checkboxes -- and voice control has nothing to disambiguate.
    const press = userEvent.setup();
    await openManager(press);
    await screen.findByDisplayValue('Beaches');

    expect(screen.getByRole('checkbox', { name: /wide area .* for Beaches/i }))
      .toBeInTheDocument();
    expect(screen.getByRole('checkbox', { name: /wide area .* for Cafes/i }))
      .toBeInTheDocument();
  });

  it('names the distance, so the box is not just "wide area"', async () => {
    // 200 m vs 150 m is the whole meaning of the setting; an admin should not
    // have to read the backend to find out what ticking it does.
    const press = userEvent.setup();
    await openManager(press);
    await screen.findByDisplayValue('Beaches');

    expect(document.body.textContent).toContain('200 m');
    expect(document.body.textContent).toContain('150 m');
  });
});

/**
 * The whole list is about 6 MB. Loading it again after every save used up the
 * database's monthly traffic allowance during one bulk edit, so a change is
 * applied to the row it changed and the list is loaded once per visit.
 */
describe('a change loads nothing else again', () => {
  const press = userEvent.setup();
  const save = () => press.click(screen.getByRole('button', { name: /save location/i }));
  const fillNew = async (name: string) => {
    await press.click(screen.getByRole('button', { name: /add location/i }));
    const dialog = await screen.findByRole('dialog');
    fireEvent.change(dialog.querySelector('input.input')!, { target: { value: name } });
    fireEvent.change(screen.getByPlaceholderText('55.9444321'), { target: { value: '10' } });
    fireEvent.change(screen.getByPlaceholderText('-3.1883749'), { target: { value: '76' } });
    await save();
  };

  it('shows an edited spot as the server saved it', async () => {
    mocks.updatePlace.mockResolvedValue({ ...FORT, place_name: 'Fort Kochi (saved)' });
    render(<Locations />);
    await openEditor(press, FORT.place_name);
    await save();

    expect(await screen.findByText('Fort Kochi (saved)')).toBeInTheDocument();
    expect(screen.queryByText(FORT.place_name)).not.toBeInTheDocument();
    expect(screen.getByText(BEACH.place_name)).toBeInTheDocument();
    expect(mocks.getPlaces).toHaveBeenCalledTimes(1);
  });

  it('adds a new spot to the list', async () => {
    mocks.createPlace.mockResolvedValue(place(3, 'Bekal Fort'));
    render(<Locations />);
    await screen.findByText(FORT.place_name);
    await fillNew('Bekal Fort');

    expect(await screen.findByText('Bekal Fort')).toBeInTheDocument();
    expect(screen.getByText(FORT.place_name)).toBeInTheDocument();
    expect(mocks.getPlaces).toHaveBeenCalledTimes(1);
  });

  it('takes a deleted spot out of the list', async () => {
    mocks.deletePlace.mockResolvedValue({ status: 'success' });
    render(<Locations />);
    let row: HTMLElement | null = await screen.findByText(FORT.place_name);
    while (row && !row.querySelector('button.icon-btn.danger')) row = row.parentElement;
    await press.click(row!.querySelector<HTMLElement>('button.icon-btn.danger')!);
    await press.click(within(await screen.findByRole('dialog')).getByRole('button', { name: /delete location/i }));

    await waitFor(() => expect(mocks.deletePlace).toHaveBeenCalledWith(FORT.id));
    await waitFor(() => expect(screen.queryByText(FORT.place_name)).not.toBeInTheDocument());
    expect(screen.getByText(BEACH.place_name)).toBeInTheDocument();
    expect(mocks.getPlaces).toHaveBeenCalledTimes(1);
  });

  it('keeps a spot added before the first load answered', async () => {
    // That load left before the spot existed, so its answer is without it.
    let first: (list: Place[]) => void = () => {};
    mocks.getPlaces
      .mockReturnValueOnce(new Promise<Place[]>(resolve => { first = resolve; }))
      .mockResolvedValue([FORT, BEACH, place(3, 'Bekal Fort')]);
    mocks.createPlace.mockResolvedValue(place(3, 'Bekal Fort'));
    render(<Locations />);
    await fillNew('Bekal Fort');
    expect(await screen.findByText('Bekal Fort')).toBeInTheDocument();

    await act(async () => { first([FORT, BEACH]); });
    expect(screen.getByText('Bekal Fort')).toBeInTheDocument();
    expect(screen.getByText(FORT.place_name)).toBeInTheDocument();
  });

  it('loads the list after a save when the first load had failed', async () => {
    mocks.getPlaces.mockRejectedValueOnce(new Error('down')).mockResolvedValue([FORT, BEACH, place(3, 'Bekal Fort')]);
    mocks.createPlace.mockResolvedValue(place(3, 'Bekal Fort'));
    render(<Locations />);
    await screen.findByRole('button', { name: /retry|try again/i });
    await fillNew('Bekal Fort');

    // Every spot, not a list holding only the new one.
    expect(await screen.findByText(FORT.place_name)).toBeInTheDocument();
    expect(screen.getByText('Bekal Fort')).toBeInTheDocument();
  });

  describe('for categories', () => {
    const BEACHES = { id: 10, name: 'Beaches', icon_name: 'waves' };
    const CHERAI = { ...place(1, 'Cherai'), categories: [BEACHES] };
    beforeEach(() => {
      mocks.getPlaces.mockResolvedValue([CHERAI, { ...place(2, 'Varkala'), categories: [BEACHES] }]);
      mocks.getCategories.mockResolvedValue([BEACHES]);
    });
    const search = (q: string) =>
      fireEvent.change(screen.getByPlaceholderText(/search locations/i), { target: { value: q } });

    it('takes a deleted category off every spot', async () => {
      mocks.deleteCategory.mockResolvedValue({ unlinked_places: 2 });
      render(<Locations />);
      await screen.findByText('Cherai');
      await press.click(screen.getByRole('button', { name: /manage categories/i }));
      await press.click(await screen.findByTitle('Delete category'));
      mocks.getCategories.mockResolvedValue([]);
      await press.click(await screen.findByRole('button', { name: /^delete$/i }));

      expect(await screen.findByRole('option', { name: 'No category (2)' })).toBeInTheDocument();
      expect(mocks.getPlaces).toHaveBeenCalledTimes(1);
    });

    it('renames a category on every spot', async () => {
      mocks.updateCategory.mockResolvedValue({ ...BEACHES, name: 'Coast' });
      render(<Locations />);
      await screen.findByText('Cherai');
      await press.click(screen.getByRole('button', { name: /manage categories/i }));
      const field = await screen.findByDisplayValue('Beaches');
      fireEvent.change(field, { target: { value: 'Coast' } });
      let row: HTMLElement | null = field;
      while (row && !row.querySelector('[title="Delete category"]')) row = row.parentElement;
      await press.click(within(row!).getByRole('button', { name: /save/i }));
      await waitFor(() => expect(mocks.updateCategory).toHaveBeenCalled());

      search('coast');
      expect(await screen.findByText('Cherai')).toBeInTheDocument();
      expect(screen.getByText('Varkala')).toBeInTheDocument();
      expect(mocks.getPlaces).toHaveBeenCalledTimes(1);
    });
  });
});
