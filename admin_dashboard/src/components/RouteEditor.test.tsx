import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { AxiosError } from 'axios';
import type { AxiosResponse } from 'axios';
import { RouteEditor } from './RouteEditor';
import type { RouteMapProps } from './RouteMap';
import type { HikingRoute, RouteSummary, Trailhead } from '../api';

const mocks = vi.hoisted(() => ({
  previewRoute: vi.fn(),
  previewOsmRoute: vi.fn(),
  createRoute: vi.fn(),
  updateRoute: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

// Leaflet needs a real layout engine, which jsdom does not have. The stub
// shows what the editor hands the map, and lets a test "click" it for the
// Draw tab: each press adds the next point along a short line.
const mapStub = vi.hoisted(() => ({ clicks: 0 }));
vi.mock('./RouteMap', () => ({
  default: (props: RouteMapProps) => {
    return (
      <div data-testid="route-map" data-path={props.path.length} data-draft={props.draft?.length ?? 0}>
        {props.onMapClick && (
          <button type="button" onClick={() => { mapStub.clicks += 1; props.onMapClick!(Number((55.9 + mapStub.clicks / 1000).toFixed(3)), -3.2); }}>
            stub map click
          </button>
        )}
      </div>
    );
  },
}));

const TRAILHEAD: Trailhead = {
  id: 7,
  place_id: 1,
  name: 'North car park',
  description: null,
  latitude: 55.9,
  longitude: -3.2,
  is_recommended: true,
  sort_order: 0,
  routes: [],
};
const SPOT = { latitude: 55.95, longitude: -3.16 };

const GPX = `<?xml version="1.0"?>
<gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1">
  <trk><trkseg>
    <trkpt lat="55.9" lon="-3.2"><ele>100</ele></trkpt>
    <trkpt lat="55.92" lon="-3.18"><ele>160</ele></trkpt>
    <trkpt lat="55.95" lon="-3.16"><ele>220</ele></trkpt>
  </trkseg></trk>
</gpx>`;
const GPX_POINTS = [[55.9, -3.2, 100], [55.92, -3.18, 160], [55.95, -3.16, 220]];

const summary = (over: Partial<RouteSummary> = {}): RouteSummary => ({
  path: [[55.9, -3.2, 100], [55.95, -3.16, 220]],
  distance_m: 1234,
  elevation_gain_m: 120,
  duration_min: 25,
  terrain: 'normal',
  elevation_source: 'gpx',
  ...over,
});

const ROUTE: HikingRoute = {
  id: 31,
  trailhead_id: 7,
  name: 'Ridge path',
  source: 'osm',
  terrain: 'rough',
  is_primary: true,
  sort_order: 0,
  path: [[55.9, -3.2, null], [55.95, -3.16, null]],
  distance_m: 2100,
  elevation_gain_m: 300,
  duration_min: 70,
};

const renderEditor = (route: HikingRoute | null = null) => {
  const onSaved = vi.fn();
  const onClose = vi.fn();
  render(<RouteEditor trailhead={TRAILHEAD} spot={SPOT} route={route} onSaved={onSaved} onClose={onClose} />);
  return { onSaved, onClose };
};

const uploadGpx = async (press: ReturnType<typeof userEvent.setup>, text = GPX) => {
  await press.click(screen.getByRole('button', { name: 'GPX' }));
  await press.upload(screen.getByLabelText(/gpx file/i), new File([text], 'walk.gpx', { type: 'application/gpx+xml' }));
};

const saveButton = () => screen.getByRole('button', { name: /save route/i });

beforeEach(() => {
  mapStub.clicks = 0;
  mocks.previewRoute.mockResolvedValue(summary());
  mocks.createRoute.mockImplementation((_tid: number, data: object) => Promise.resolve({ ...ROUTE, ...data, id: 40 }));
  mocks.updateRoute.mockImplementation((_rid: number, data: object) => Promise.resolve({ ...ROUTE, ...data }));
});

describe('RouteEditor', () => {
  it('shows the OpenStreetMap reason sentence and offers nothing to save', async () => {
    mocks.previewOsmRoute.mockResolvedValue({ reason: 'No mapped footpath connects the trailhead to the spot' });
    const press = userEvent.setup();
    renderEditor();
    await press.type(screen.getByLabelText(/route name/i), 'Ridge path');

    await press.click(screen.getByRole('button', { name: /find a path on openstreetmap/i }));

    expect(await screen.findByText('No mapped footpath connects the trailhead to the spot')).toBeInTheDocument();
    expect(mocks.previewOsmRoute).toHaveBeenCalledWith(7);
    expect(saveButton()).toBeDisabled();
  });

  it('saves an OpenStreetMap route from the full points it measured, not the simplified line', async () => {
    const full = [[55.9, -3.2, null], [55.91, -3.19, null], [55.93, -3.17, null], [55.95, -3.16, null]];
    mocks.previewOsmRoute.mockResolvedValue({ ...summary({ elevation_source: 'dem' }), points: full });
    const press = userEvent.setup();
    renderEditor();
    await press.type(screen.getByLabelText(/route name/i), 'Ridge path');
    await press.click(screen.getByRole('button', { name: /find a path on openstreetmap/i }));
    await waitFor(() => expect(saveButton()).toBeEnabled());
    await press.click(saveButton());

    await waitFor(() => expect(mocks.createRoute).toHaveBeenCalledWith(7, expect.objectContaining({
      source: 'osm', points: full,
    })));
  });

  it('previews the points parsed from an uploaded GPX file', async () => {
    const press = userEvent.setup();
    renderEditor();
    await uploadGpx(press);

    await waitFor(() => expect(mocks.previewRoute).toHaveBeenCalledTimes(1));
    expect(mocks.previewRoute).toHaveBeenCalledWith({ points: GPX_POINTS, terrain: 'normal' });
    expect(await screen.findByText('1.2 km')).toBeInTheDocument();
    expect(screen.getByText('+120 m climb')).toBeInTheDocument();
    expect(screen.getByText('25 min')).toBeInTheDocument();
    expect(screen.getByText('Elevation from GPX')).toBeInTheDocument();
  });

  it('keeps Save disabled until there is a preview', async () => {
    const press = userEvent.setup();
    renderEditor();
    await press.type(screen.getByLabelText(/route name/i), 'Ridge path');
    expect(saveButton()).toBeDisabled();

    await uploadGpx(press);
    await waitFor(() => expect(saveButton()).toBeEnabled());
  });

  it('saves the name, terrain, source and the very points it previewed', async () => {
    const press = userEvent.setup();
    const { onSaved } = renderEditor();
    await press.type(screen.getByLabelText(/route name/i), '  Ridge path ');
    await uploadGpx(press);
    await screen.findByText('1.2 km');

    await press.selectOptions(screen.getByLabelText(/terrain/i), 'rough');
    await waitFor(() => expect(mocks.previewRoute).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(saveButton()).toBeEnabled());
    await press.click(saveButton());

    await waitFor(() => expect(mocks.createRoute).toHaveBeenCalledTimes(1));
    expect(mocks.createRoute).toHaveBeenCalledWith(7, {
      name: 'Ridge path',
      source: 'gpx',
      terrain: 'rough',
      points: GPX_POINTS,
      is_primary: false,
    });
    await waitFor(() => expect(onSaved).toHaveBeenCalled());
  });

  it('re-previews with the new terrain when the terrain changes', async () => {
    const press = userEvent.setup();
    renderEditor();
    await uploadGpx(press);
    await screen.findByText('1.2 km');

    mocks.previewRoute.mockResolvedValue(summary({ terrain: 'very_rough', duration_min: 38 }));
    await press.selectOptions(screen.getByLabelText(/terrain/i), 'very_rough');

    await waitFor(() => expect(mocks.previewRoute).toHaveBeenLastCalledWith({ points: GPX_POINTS, terrain: 'very_rough' }));
    expect(await screen.findByText('38 min')).toBeInTheDocument();
  });

  it('says the climb and time are unknown when there are no heights, never 0, and retries', async () => {
    mocks.previewRoute.mockResolvedValue(summary({ elevation_gain_m: null, duration_min: null, elevation_source: null }));
    const press = userEvent.setup();
    renderEditor();
    await uploadGpx(press);

    expect(await screen.findByText('climb unknown')).toBeInTheDocument();
    expect(screen.getByText('time unknown — no elevation data')).toBeInTheDocument();
    expect(screen.queryByText(/0 min/)).not.toBeInTheDocument();
    expect(screen.queryByText(/\+0 m/)).not.toBeInTheDocument();

    mocks.previewRoute.mockResolvedValue(summary({ elevation_source: 'dem' }));
    await press.click(screen.getByRole('button', { name: /retry elevation/i }));

    expect(await screen.findByText('Elevation from terrain data')).toBeInTheDocument();
    expect(mocks.previewRoute).toHaveBeenCalledTimes(2);
    expect(mocks.previewRoute).toHaveBeenLastCalledWith({ points: GPX_POINTS, terrain: 'normal' });
  });

  it('refuses more than 20,000 points before calling the server', async () => {
    const press = userEvent.setup();
    renderEditor();
    await press.click(screen.getByRole('button', { name: 'Paste' }));
    const lines = Array.from({ length: 20001 }, (_, i) => `55.${String(i).padStart(5, '0')}, -3.2`).join('\n');
    // Pasted, not typed: typing 20,001 lines through user-event takes minutes.
    const box = screen.getByLabelText(/coordinates/i) as HTMLTextAreaElement;
    await press.click(box);
    await press.paste(lines);
    await press.click(screen.getByRole('button', { name: /preview pasted route/i }));

    expect(await screen.findByText(/20,001 points/)).toBeInTheDocument();
    expect(screen.getByText(/at most 20,000/)).toBeInTheDocument();
    expect(mocks.previewRoute).not.toHaveBeenCalled();
  });

  it('shows a 422 refusal as the sentence the server gave', async () => {
    mocks.previewRoute.mockRejectedValue(new AxiosError('Request failed with status code 422', 'ERR_BAD_REQUEST',
      undefined, undefined, {
        status: 422,
        data: { detail: [{ loc: ['body', 'points', 1, 0], msg: 'Input should be a finite number', type: 'finite_number' }] },
      } as AxiosResponse));
    const press = userEvent.setup();
    renderEditor();
    await uploadGpx(press);

    expect(await screen.findByText(/point 2: Input should be a finite number/)).toBeInTheDocument();
    expect(screen.queryByText(/status code 422/)).not.toBeInTheDocument();
  });

  it('shows a GPX that cannot be read, and makes no call', async () => {
    const press = userEvent.setup();
    renderEditor();
    await uploadGpx(press, '<gpx><trk>');

    expect(await screen.findByText(/not a valid GPX file/i)).toBeInTheDocument();
    expect(mocks.previewRoute).not.toHaveBeenCalled();
  });

  it('draws a route from clicks on the map, with undo', async () => {
    const press = userEvent.setup();
    renderEditor();
    await press.click(screen.getByRole('button', { name: 'Draw' }));
    const click = async () => press.click(await screen.findByRole('button', { name: 'stub map click' }));

    await click();
    const previewDrawn = screen.getByRole('button', { name: /preview drawn route/i });
    expect(previewDrawn).toBeDisabled();
    await click();
    await click();
    await press.click(screen.getByRole('button', { name: /undo/i }));
    expect(screen.getByTestId('route-map')).toHaveAttribute('data-draft', '2');

    await press.click(previewDrawn);
    await waitFor(() => expect(mocks.previewRoute).toHaveBeenCalledWith({
      points: [[55.901, -3.2, null], [55.902, -3.2, null]],
      terrain: 'normal',
    }));
  });

  it('renames an existing route without resending its path', async () => {
    const press = userEvent.setup();
    const { onSaved } = renderEditor(ROUTE);
    const name = screen.getByLabelText(/route name/i);
    expect(name).toHaveValue('Ridge path');
    // The saved stats show straight away, so Save works without a preview.
    expect(screen.getByText('2.1 km')).toBeInTheDocument();

    await press.clear(name);
    await press.type(name, 'Ridge loop');
    await press.click(saveButton());

    await waitFor(() => expect(mocks.updateRoute).toHaveBeenCalledWith(31, { name: 'Ridge loop', terrain: 'rough' }));
    expect(mocks.createRoute).not.toHaveBeenCalled();
    await waitFor(() => expect(onSaved).toHaveBeenCalled());
  });

  it('sends the new points when an existing route gets a new path', async () => {
    const press = userEvent.setup();
    renderEditor(ROUTE);
    await uploadGpx(press);
    await screen.findByText('1.2 km');
    await press.click(saveButton());

    await waitFor(() => expect(mocks.updateRoute).toHaveBeenCalledWith(31, {
      name: 'Ridge path', terrain: 'rough', points: GPX_POINTS, source: 'gpx',
    }));
  });
});
