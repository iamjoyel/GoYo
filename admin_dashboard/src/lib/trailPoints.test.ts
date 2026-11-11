import { describe, expect, it } from 'vitest';
import { formatDistance, formatDuration, parseGpx, parsePasted } from './trailPoints';

const gpx = (body: string) =>
  `<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="test" xmlns="http://www.topografix.com/GPX/1/1">${body}</gpx>`;

describe('parseGpx', () => {
  it('reads track points with their elevations', () => {
    const points = parseGpx(gpx(`
      <trk><trkseg>
        <trkpt lat="55.9441" lon="-3.1618"><ele>45.5</ele></trkpt>
        <trkpt lat="55.9446" lon="-3.1625"><ele>60</ele></trkpt>
        <trkpt lat="55.9452" lon="-3.1631"><ele>80.2</ele></trkpt>
      </trkseg></trk>`));
    expect(points).toEqual([
      [55.9441, -3.1618, 45.5],
      [55.9446, -3.1625, 60],
      [55.9452, -3.1631, 80.2],
    ]);
  });

  it('falls back to route points, and keeps a missing height as null', () => {
    // Null, not 0: a point at sea level and a point with no height are
    // different things, and the backend fills the gap from terrain data.
    const points = parseGpx(gpx(`
      <rte>
        <rtept lat="55.9441" lon="-3.1618"></rtept>
        <rtept lat="55.9452" lon="-3.1631"><ele>80</ele></rtept>
      </rte>`));
    expect(points).toEqual([
      [55.9441, -3.1618, null],
      [55.9452, -3.1631, 80],
    ]);
  });

  it('prefers the track when a file has both', () => {
    const points = parseGpx(gpx(`
      <rte><rtept lat="1" lon="1"/><rtept lat="2" lon="2"/></rte>
      <trk><trkseg><trkpt lat="3" lon="3"/><trkpt lat="4" lon="4"/></trkseg></trk>`));
    expect(points.map(p => p[0])).toEqual([3, 4]);
  });

  it('refuses a file that is not XML', () => {
    expect(() => parseGpx('<gpx><trk>')).toThrow(/not a valid GPX/i);
  });

  it('refuses a file with no points', () => {
    expect(() => parseGpx(gpx('<metadata><name>Empty</name></metadata>'))).toThrow(/no track or route points/i);
  });

  it('refuses a point outside the globe, naming it', () => {
    expect(() => parseGpx(gpx(`
      <trk><trkseg>
        <trkpt lat="55.9" lon="-3.1"/>
        <trkpt lat="95" lon="-3.1"/>
      </trkseg></trk>`))).toThrow(/point 2/i);
  });
});

describe('parsePasted', () => {
  it('reads one "lat, lon" or "lat lon" per line', () => {
    expect(parsePasted('55.9441, -3.1618\n\n55.9452 -3.1631\n')).toEqual([
      [55.9441, -3.1618, null],
      [55.9452, -3.1631, null],
    ]);
  });

  it('names the line that is wrong', () => {
    expect(() => parsePasted('55.9441, -3.1618\n55.9452, nope\n55.95, -3.16')).toThrow(/line 2/i);
  });

  it('refuses an out-of-range or non-finite value', () => {
    expect(() => parsePasted('55.9, -3.1\n55.9, 200')).toThrow(/line 2/i);
    expect(() => parsePasted('55.9, -3.1\nNaN, -3.1')).toThrow(/line 2/i);
    expect(() => parsePasted('55.9, -3.1\nInfinity, -3.1')).toThrow(/line 2/i);
  });

  it('swaps a GeoJSON LineString from [lon, lat] to [lat, lon]', () => {
    const line = { type: 'LineString', coordinates: [[-3.1618, 55.9441], [-3.1631, 55.9452, 80]] };
    expect(parsePasted(JSON.stringify(line))).toEqual([
      [55.9441, -3.1618, null],
      [55.9452, -3.1631, 80],
    ]);
  });

  it('accepts a GeoJSON Feature wrapping a LineString', () => {
    const feature = {
      type: 'Feature',
      properties: {},
      geometry: { type: 'LineString', coordinates: [[-3.1618, 55.9441], [-3.1631, 55.9452]] },
    };
    expect(parsePasted(JSON.stringify(feature))[0]).toEqual([55.9441, -3.1618, null]);
  });

  it('refuses GeoJSON that is not a line', () => {
    expect(() => parsePasted(JSON.stringify({ type: 'Point', coordinates: [-3.1, 55.9] }))).toThrow(/LineString/);
  });

  it('needs at least two points to be a path', () => {
    expect(() => parsePasted('55.9441, -3.1618')).toThrow(/at least two/i);
    expect(() => parsePasted('   ')).toThrow(/at least two/i);
  });
});

describe('formatDistance', () => {
  it('uses metres under a kilometre and one decimal above', () => {
    expect(formatDistance(850)).toBe('850 m');
    expect(formatDistance(849.6)).toBe('850 m');
    expect(formatDistance(1100)).toBe('1.1 km');
    expect(formatDistance(1049)).toBe('1.0 km');
  });

  it('does not show "1000 m" for a distance that rounds up to a kilometre', () => {
    expect(formatDistance(999.7)).toBe('1.0 km');
  });
});

describe('formatDuration', () => {
  it('uses minutes under an hour and h + padded minutes above', () => {
    expect(formatDuration(18)).toBe('18 min');
    expect(formatDuration(65)).toBe('1 h 05 min');
    expect(formatDuration(120)).toBe('2 h 00 min');
  });

  it('rounds before splitting, so 59.6 minutes is an hour', () => {
    expect(formatDuration(59.6)).toBe('1 h 00 min');
  });
});
