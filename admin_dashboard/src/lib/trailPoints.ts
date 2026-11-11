import type { TrailPoint } from '../api';

/**
 * Turning what an admin uploads or pastes into a point list, in the browser.
 *
 * GPX is parsed here rather than on the server on purpose: the backend only
 * ever receives numbers, so it never parses uploaded XML and there is no
 * entity-expansion or XXE surface to defend. Every value is checked to be
 * finite and on the globe before it leaves, because NaN passes every `>`
 * range check (it is false against everything), so the checks below are
 * written as "inside the range" rather than "outside it".
 */

const isLat = (n: number) => Number.isFinite(n) && n >= -90 && n <= 90;
const isLon = (n: number) => Number.isFinite(n) && n >= -180 && n <= 180;

// Number('') and Number(null) are 0, which would put a blank coordinate on
// the equator. A missing value has to stay missing.
const toNumber = (raw: string | null | undefined) =>
  raw == null || raw.trim() === '' ? NaN : Number(raw);

const needTwo = (points: TrailPoint[]) => {
  if (points.length < 2) throw new Error('A route needs at least two points.');
  return points;
};

export function parseGpx(text: string): TrailPoint[] {
  const doc = new DOMParser().parseFromString(text, 'application/xml');
  if (doc.getElementsByTagName('parsererror').length > 0) {
    throw new Error('This is not a valid GPX file: the XML could not be read.');
  }
  // Track points are the recorded walk; route points are a planned line
  // through waypoints, so they are only the fallback. The '*' namespace match
  // covers both the default GPX namespace and a prefixed one.
  let nodes = Array.from(doc.getElementsByTagNameNS('*', 'trkpt'));
  if (nodes.length === 0) nodes = Array.from(doc.getElementsByTagNameNS('*', 'rtept'));
  if (nodes.length === 0) throw new Error('This GPX file has no track or route points.');

  const points = nodes.map((node, i): TrailPoint => {
    const lat = toNumber(node.getAttribute('lat'));
    const lon = toNumber(node.getAttribute('lon'));
    if (!isLat(lat) || !isLon(lon)) {
      throw new Error(`GPX point ${i + 1} has no valid latitude and longitude.`);
    }
    // A height that is missing or unreadable is null, never 0: the backend
    // looks up terrain heights for a path that lacks them.
    const ele = toNumber(node.getElementsByTagNameNS('*', 'ele')[0]?.textContent);
    return [lat, lon, Number.isFinite(ele) ? ele : null];
  });
  return needTwo(points);
}

function parseGeoJson(text: string): TrailPoint[] {
  let data: unknown;
  try {
    data = JSON.parse(text);
  } catch {
    throw new Error('This looks like JSON but could not be read.');
  }
  type Geometry = { type?: string; coordinates?: unknown };
  const obj = data as Geometry & { geometry?: Geometry };
  const geometry = obj?.type === 'Feature' ? obj.geometry : obj;
  if (geometry?.type !== 'LineString' || !Array.isArray(geometry.coordinates)) {
    throw new Error('GeoJSON must be a LineString, or a Feature holding one.');
  }
  const points = geometry.coordinates.map((pos: unknown, i): TrailPoint => {
    // GeoJSON is [lon, lat, ele?]: the opposite order to everything else here.
    const [lon, lat, ele] = Array.isArray(pos) ? pos.map(v => (typeof v === 'number' ? v : NaN)) : [];
    if (!isLat(lat) || !isLon(lon)) {
      throw new Error(`GeoJSON position ${i + 1} has no valid longitude and latitude.`);
    }
    return [lat, lon, ele !== undefined && Number.isFinite(ele) ? ele : null];
  });
  return needTwo(points);
}

/**
 * One `lat, lon` (or `lat lon`) per line, or a GeoJSON LineString / Feature.
 * Blank lines are skipped, but line numbers in errors count them, so the
 * number matches what the admin sees in the box.
 */
export function parsePasted(text: string): TrailPoint[] {
  const trimmed = text.trim();
  if (trimmed.startsWith('{')) return parseGeoJson(trimmed);

  const points: TrailPoint[] = [];
  text.split(/\r?\n/).forEach((line, i) => {
    if (!line.trim()) return;
    const parts = line.trim().split(/[\s,]+/);
    const [lat, lon] = parts.map(toNumber);
    if (parts.length !== 2 || !isLat(lat) || !isLon(lon)) {
      throw new Error(`Line ${i + 1} is not "latitude, longitude" on the globe: ${line.trim()}`);
    }
    points.push([lat, lon, null]);
  });
  return needTwo(points);
}

/** Great-circle metres between two [lat, lon] points (haversine). */
export function distanceM(a: readonly [number, number], b: readonly [number, number]): number {
  const rad = (d: number) => (d * Math.PI) / 180;
  const dLat = rad(b[0] - a[0]);
  const dLon = rad(b[1] - a[1]);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a[0])) * Math.cos(rad(b[0])) * Math.sin(dLon / 2) ** 2;
  return 2 * 6371000 * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** "850 m" under a kilometre, "1.1 km" from there. */
export function formatDistance(m: number): string {
  // Decided on the rounded value, so 999.7 m reads "1.0 km", not "1000 m".
  const metres = Math.round(m);
  return metres < 1000 ? `${metres} m` : `${(m / 1000).toFixed(1)} km`;
}

/** "18 min" under an hour, "1 h 05 min" from there. */
export function formatDuration(min: number): string {
  // Rounded before splitting, so 59.6 is "1 h 00 min" and never "60 min".
  const total = Math.round(min);
  if (total < 60) return `${total} min`;
  return `${Math.floor(total / 60)} h ${String(total % 60).padStart(2, '0')} min`;
}
