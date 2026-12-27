import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { ContentManager } from './ContentManager';
import type { Destination, Highlight, HomeConfig } from '../api';

const mocks = vi.hoisted(() => ({
  getHighlights: vi.fn(),
  getDestinations: vi.fn(),
  getConfig: vi.fn(),
  getPlaces: vi.fn(),
  saveConfig: vi.fn(),
  toggleHighlight: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  // strictApi, not `{ ...actual.api, ...mocks }`: anything this file forgets
  // to stub must fail here rather than quietly reach the network.
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const HIGHLIGHTS: Highlight[] = [
  { id: 1, title: 'Backwaters at dawn', active: true, image_url: null, place_id: null },
  { id: 2, title: 'Fort Kochi walk', active: false, image_url: null, place_id: null },
];
const DESTINATIONS: Destination[] = [
  { id: 1, title: 'Kochi', price: '₹9,000', image_url: null },
];
const CONFIG: HomeConfig = {
  hero_title: 'Find your next place',
  hero_subtitle: 'Spots worth the detour',
  categories: ['Beaches', 'Forts'],
  hero_image: '/uploads/hero.png',
  dest_mode: 'manual',
};

const saveButton = () => screen.queryByRole('button', { name: /save changes/i });
const modeButton = (name: RegExp) => screen.getByRole('button', { name });

beforeEach(() => {
  mocks.getHighlights.mockResolvedValue(HIGHLIGHTS);
  mocks.getDestinations.mockResolvedValue(DESTINATIONS);
  mocks.getConfig.mockResolvedValue(CONFIG);
  mocks.getPlaces.mockResolvedValue([]);
  mocks.saveConfig.mockResolvedValue({});
});

describe('when everything loads', () => {
  it('shows the configuration and lets it be saved', async () => {
    render(<ContentManager />);

    expect(await screen.findByDisplayValue(CONFIG.hero_title)).toBeInTheDocument();
    expect(saveButton()).toBeEnabled();
    expect(modeButton(/automatic/i)).toBeEnabled();
    expect(modeButton(/manual/i)).toBeEnabled();
    // The live mode is the one the server reported, and it is marked as such
    // — the other half of "says neither mode is the live one" below. Read off
    // the CSSOM rather than the style attribute, which jsdom rewrites
    // (`background: transparent` comes back out as `background: none`).
    expect(modeButton(/manual/i).style.color).toBe('rgb(255, 255, 255)');
    expect(modeButton(/automatic/i).style.backgroundColor).toBe('transparent');
  });

  it('saves the configuration when asked', async () => {
    const press = userEvent.setup();
    render(<ContentManager />);
    await screen.findByDisplayValue(CONFIG.hero_title);

    await press.click(saveButton()!);

    await waitFor(() => expect(mocks.saveConfig).toHaveBeenCalledTimes(1));
    expect(mocks.saveConfig).toHaveBeenCalledWith(expect.objectContaining({
      hero_title: CONFIG.hero_title,
    }));
  });
});

/**
 * Audit finding B1, and the reason this file exists.
 *
 * `config` falls back to empty strings and an empty category list, and
 * `api.saveConfig` is a full PUT of that object. The page used to discard a
 * failed `getConfig()` with `.catch(() => {})`, so an outage left a form that
 * looked like real, empty content next to a live Save button — and the
 * one-click destinations toggle PUTs the same object. Either one would have
 * blanked the live home page for every traveller in the app.
 */
describe('when the configuration cannot be loaded', () => {
  beforeEach(() => {
    mocks.getConfig.mockRejectedValue(new Error('network down'));
  });

  it('offers nothing that could write the empty defaults', async () => {
    render(<ContentManager />);

    await screen.findByText(/could not be loaded/i);
    expect(saveButton()).not.toBeInTheDocument();
    expect(modeButton(/automatic/i)).toBeDisabled();
    expect(modeButton(/manual/i)).toBeDisabled();
    // The form itself is gone, so there is nothing to type into either.
    expect(screen.queryByDisplayValue(CONFIG.hero_title)).not.toBeInTheDocument();
  });

  it('never calls saveConfig, however the page is poked', async () => {
    const press = userEvent.setup();
    render(<ContentManager />);
    await screen.findByText(/could not be loaded/i);

    // Clicking a disabled control is a no-op, but assert on the outcome that
    // matters rather than on the attribute that currently prevents it.
    await press.click(modeButton(/automatic/i));
    await press.click(modeButton(/manual/i));

    expect(mocks.saveConfig).not.toHaveBeenCalled();
  });

  it('still shows the content that did load', async () => {
    // Otherwise this suite would pass just as well on a page that rendered
    // nothing at all.
    render(<ContentManager />);

    expect(await screen.findByText('Backwaters at dawn')).toBeInTheDocument();
    expect(screen.getByText('Kochi')).toBeInTheDocument();
  });

  it('says neither mode is the live one', async () => {
    render(<ContentManager />);
    await screen.findByText(/could not be loaded/i);

    // Before the fix the toggle fell back to `'manual'` and highlighted it,
    // stating as live a setting nobody had managed to read.
    for (const name of [/automatic/i, /manual/i]) {
      expect(modeButton(name).style.backgroundColor).toBe('transparent');
      expect(modeButton(name).style.color).not.toBe('rgb(255, 255, 255)');
    }
  });

  it('recovers when the retry succeeds', async () => {
    const press = userEvent.setup();
    render(<ContentManager />);
    await screen.findAllByText(/could not be loaded/i);

    mocks.getConfig.mockResolvedValue(CONFIG);
    await press.click(screen.getAllByRole('button', { name: /try again/i })[0]);

    expect(await screen.findByDisplayValue(CONFIG.hero_title)).toBeInTheDocument();
    expect(saveButton()).toBeInTheDocument();
  });
});

describe('when a list cannot be loaded', () => {
  it('does not report an empty section as having no content', async () => {
    mocks.getHighlights.mockRejectedValue(new Error('network down'));
    render(<ContentManager />);

    await screen.findByText(/could not be loaded/i);
    expect(screen.queryByText(/no highlights yet/i)).not.toBeInTheDocument();
    // The sections that did load are untouched.
    expect(screen.getByText('Kochi')).toBeInTheDocument();
    expect(saveButton()).toBeInTheDocument();
  });
});

describe('after a change', () => {
  // The spots are only for picking from, and all of them are about 6 MB.
  it('reloads the content but not every spot', async () => {
    mocks.toggleHighlight.mockResolvedValue({});
    const press = userEvent.setup();
    render(<ContentManager />);
    await press.click((await screen.findAllByTitle(/toggle visibility/i))[0]);

    await waitFor(() => expect(mocks.getHighlights).toHaveBeenCalledTimes(2));
    expect(mocks.getPlaces).toHaveBeenCalledTimes(1);
  });

  it('asks for the spots again while they have never loaded', async () => {
    mocks.getPlaces.mockRejectedValueOnce(new Error('down'));
    mocks.toggleHighlight.mockResolvedValue({});
    const press = userEvent.setup();
    render(<ContentManager />);
    await press.click((await screen.findAllByTitle(/toggle visibility/i))[0]);

    await waitFor(() => expect(mocks.getPlaces).toHaveBeenCalledTimes(2));
  });
});
