import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { TrailheadsPanel } from './TrailheadsPanel';
import type { HikingRoute, Trailhead } from '../api';

const mocks = vi.hoisted(() => ({
  getTrailheads: vi.fn(),
  createTrailhead: vi.fn(),
  updateTrailhead: vi.fn(),
  deleteTrailhead: vi.fn(),
  updateRoute: vi.fn(),
  deleteRoute: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

// The editor's map needs Leaflet, which jsdom cannot run.
vi.mock('./RouteMap', () => ({ default: () => <div data-testid="route-map" /> }));

const route = (id: number, name: string, over: Partial<HikingRoute> = {}): HikingRoute => ({
  id,
  trailhead_id: 7,
  name,
  source: 'osm',
  terrain: 'normal',
  is_primary: false,
  sort_order: id,
  path: [[55.9, -3.2, null], [55.95, -3.16, null]],
  distance_m: 1234,
  elevation_gain_m: 120,
  duration_min: 25,
  ...over,
});

const trailhead = (id: number, name: string, over: Partial<Trailhead> = {}): Trailhead => ({
  id,
  place_id: 1,
  name,
  description: null,
  latitude: 55.9,
  longitude: -3.2,
  is_recommended: false,
  sort_order: id,
  routes: [],
  ...over,
});

const NORTH = trailhead(7, 'North car park', {
  is_recommended: true,
  routes: [
    route(31, 'Ridge path', { is_primary: true }),
    route(32, 'Valley path', { elevation_gain_m: null, duration_min: null, distance_m: 850 }),
  ],
});
const SOUTH = trailhead(8, 'South gate');

const SPOT = { latitude: 55.95, longitude: -3.16 };

/** A promise the test settles by hand, to order two loads. */
function deferred<T>() {
  let resolve!: (v: T) => void;
  const promise = new Promise<T>(r => { resolve = r; });
  return { promise, resolve };
}

beforeEach(() => {
  mocks.getTrailheads.mockResolvedValue([NORTH, SOUTH]);
  mocks.createTrailhead.mockImplementation((_pid: number, data: object) => Promise.resolve({ ...SOUTH, ...data, id: 9 }));
  mocks.updateTrailhead.mockImplementation((id: number, data: object) => Promise.resolve({ ...SOUTH, ...data, id }));
  mocks.deleteTrailhead.mockResolvedValue({ ok: true });
  mocks.updateRoute.mockImplementation((id: number, data: object) => Promise.resolve({ ...route(id, 'r'), ...data }));
  mocks.deleteRoute.mockResolvedValue({ ok: true });
});

const card = async (name: string) => {
  const heading = await screen.findByText(name);
  return heading.closest<HTMLElement>('[data-trailhead]')!;
};

describe('TrailheadsPanel', () => {
  it('lists the trailheads and their routes, saying unknown rather than 0', async () => {
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);

    const north = await card('North car park');
    expect(within(north).getByText('Ridge path')).toBeInTheDocument();
    expect(within(north).getByText(/1\.2 km/)).toBeInTheDocument();
    expect(within(north).getByText(/\+120 m climb/)).toBeInTheDocument();
    expect(within(north).getByText(/25 min/)).toBeInTheDocument();
    const valley = within(north).getByText('Valley path').closest<HTMLElement>('[data-route]')!;
    expect(within(valley).getByText(/850 m/)).toBeInTheDocument();
    expect(within(valley).getByText(/climb unknown/)).toBeInTheDocument();
    expect(within(valley).getByText(/time unknown — no elevation data/)).toBeInTheDocument();
    expect(within(valley).queryByText(/0 min/)).not.toBeInTheDocument();
    expect(mocks.getTrailheads).toHaveBeenCalledWith(1);
  });

  it('adds a trailhead with numeric coordinates, then reloads', async () => {
    mocks.getTrailheads.mockResolvedValue([]);
    const press = userEvent.setup();
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);
    await press.click(await screen.findByRole('button', { name: /add trailhead/i }));

    await press.type(screen.getByLabelText(/trailhead name/i), 'North car park');
    await press.type(screen.getByLabelText(/trailhead latitude/i), '55.9012345');
    await press.type(screen.getByLabelText(/trailhead longitude/i), '-3.2');
    await press.click(screen.getByRole('button', { name: /save trailhead/i }));

    await waitFor(() => expect(mocks.createTrailhead).toHaveBeenCalledTimes(1));
    expect(mocks.createTrailhead).toHaveBeenCalledWith(1, {
      name: 'North car park',
      description: null,
      latitude: 55.9012345,
      longitude: -3.2,
      is_recommended: false,
    });
    await waitFor(() => expect(mocks.getTrailheads).toHaveBeenCalledTimes(2));
  });

  it('refuses a latitude off the globe and makes no call', async () => {
    mocks.getTrailheads.mockResolvedValue([]);
    const press = userEvent.setup();
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);
    await press.click(await screen.findByRole('button', { name: /add trailhead/i }));

    await press.type(screen.getByLabelText(/trailhead name/i), 'North car park');
    await press.type(screen.getByLabelText(/trailhead latitude/i), '95');
    await press.type(screen.getByLabelText(/trailhead longitude/i), '-3.2');
    await press.click(screen.getByRole('button', { name: /save trailhead/i }));

    expect(await screen.findByText(/latitude must be a number from -90 to 90/i)).toBeInTheDocument();
    expect(mocks.createTrailhead).not.toHaveBeenCalled();
  });

  it('refuses a blank latitude rather than reading it as 0', async () => {
    mocks.getTrailheads.mockResolvedValue([]);
    const press = userEvent.setup();
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);
    await press.click(await screen.findByRole('button', { name: /add trailhead/i }));

    await press.type(screen.getByLabelText(/trailhead name/i), 'North car park');
    await press.type(screen.getByLabelText(/trailhead longitude/i), '-3.2');
    await press.click(screen.getByRole('button', { name: /save trailhead/i }));

    expect(await screen.findByText(/latitude must be a number/i)).toBeInTheDocument();
    expect(mocks.createTrailhead).not.toHaveBeenCalled();
  });

  it('recommends a trailhead from its radio', async () => {
    const press = userEvent.setup();
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);

    await press.click(await screen.findByRole('radio', { name: /recommend south gate/i }));

    await waitFor(() => expect(mocks.updateTrailhead).toHaveBeenCalledWith(8, { is_recommended: true }));
  });

  it('confirms a delete naming the trailhead and its routes, then deletes', async () => {
    const press = userEvent.setup();
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);
    const north = await card('North car park');

    await press.click(within(north).getByRole('button', { name: /delete trailhead north car park/i }));
    const dialog = await screen.findByRole('dialog', { name: /delete trailhead/i });
    expect(dialog).toHaveTextContent('North car park');
    expect(dialog).toHaveTextContent('2 routes');
    expect(mocks.deleteTrailhead).not.toHaveBeenCalled();

    await press.click(within(dialog).getByRole('button', { name: /^delete$/i }));
    await waitFor(() => expect(mocks.deleteTrailhead).toHaveBeenCalledWith(7));
  });

  it('makes a route the main one from its star', async () => {
    const press = userEvent.setup();
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);

    await press.click(await screen.findByRole('button', { name: /make valley path the main route/i }));

    await waitFor(() => expect(mocks.updateRoute).toHaveBeenCalledWith(32, { is_primary: true }));
  });

  it('drops a late answer for the place it was showing before', async () => {
    const forA = deferred<Trailhead[]>();
    mocks.getTrailheads.mockImplementation((placeId: number) =>
      placeId === 1 ? forA.promise : Promise.resolve([SOUTH]));
    const { rerender } = render(<TrailheadsPanel placeId={1} spot={SPOT} />);
    rerender(<TrailheadsPanel placeId={2} spot={SPOT} />);
    await screen.findByText('South gate');

    forA.resolve([NORTH]);
    await forA.promise;
    // Let the stale .then run before looking.
    await new Promise(r => setTimeout(r, 0));

    expect(screen.queryByText('North car park')).not.toBeInTheDocument();
    expect(screen.getByText('South gate')).toBeInTheDocument();
  });

  it('shows a failed load as a failure with a retry, not as no trailheads', async () => {
    mocks.getTrailheads.mockRejectedValueOnce(new Error('Could not reach the server.'));
    const press = userEvent.setup();
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);

    expect(await screen.findByText('Could not reach the server.')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /add trailhead/i })).not.toBeInTheDocument();
    expect(screen.queryByText(/no trailheads yet/i)).not.toBeInTheDocument();

    await press.click(screen.getByRole('button', { name: /try again/i }));
    expect(await screen.findByText('North car park')).toBeInTheDocument();
  });

  it('opens the route editor from Add route', async () => {
    const press = userEvent.setup();
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);
    const north = await card('North car park');

    await press.click(within(north).getByRole('button', { name: /add route/i }));

    expect(await screen.findByRole('dialog', { name: /add a route from north car park/i })).toBeInTheDocument();
  });

  it('warns when a route no longer starts at its trailhead or ends at the spot', async () => {
    // The trailhead was moved ~1.1 km north after this route was drawn, and
    // the route stops ~1.1 km short of the spot.
    mocks.getTrailheads.mockResolvedValue([trailhead(7, 'North car park', {
      latitude: 55.91,
      routes: [route(31, 'Old line', { path: [[55.9, -3.2, null], [55.94, -3.16, null]] })],
    })]);
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);

    const north = await card('North car park');
    expect(within(north).getByText(/starts 1\.1 km from this trailhead/i)).toBeInTheDocument();
    expect(within(north).getByText(/ends 1\.1 km from the spot/i)).toBeInTheDocument();
  });

  it('says nothing about a route that starts and ends where it should', async () => {
    render(<TrailheadsPanel placeId={1} spot={SPOT} />);
    const north = await card('North car park');
    expect(within(north).queryByText(/starts .* from this trailhead|ends .* from the spot/i)).not.toBeInTheDocument();
  });
});
