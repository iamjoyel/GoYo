import 'leaflet/dist/leaflet.css';
import { useEffect, useMemo } from 'react';
import { latLngBounds } from 'leaflet';
import type { LatLngTuple } from 'leaflet';
import { CircleMarker, MapContainer, Polyline, TileLayer, Tooltip, useMap, useMapEvents } from 'react-leaflet';

/**
 * The route editor's map. Loaded only through `React.lazy` from RouteEditor,
 * so Leaflet and its stylesheet stay in their own chunk and the rest of the
 * dashboard never downloads them.
 *
 * Every marker is a `CircleMarker`, never a `Marker`: Leaflet's default pin
 * finds its icon image by reading a URL out of its own CSS at runtime, which
 * a bundler breaks (the pin renders as a broken image). Circles are drawn as
 * SVG and need no image at all.
 */
export interface RouteMapProps {
  trailhead: LatLngTuple;
  spot: LatLngTuple;
  /** The previewed route. Empty until there is a preview. */
  path: LatLngTuple[];
  /** Points placed so far on the Draw tab, shown dashed until previewed. */
  draft?: LatLngTuple[];
  /** Set only while drawing; a click then adds a point. */
  onMapClick?: (lat: number, lon: number) => void;
}

// Copies of the --accent, --success, --warning and --muted tokens in
// index.css, kept in sync by hand: Leaflet writes colours into SVG
// attributes, and an attribute cannot read a CSS variable.
const ACCENT = '#5b7cfa';
const TRAILHEAD = '#34d399';
const SPOT = '#fbbf24';
const DRAFT = '#98a1b3';

function FitTo({ points }: { points: LatLngTuple[] }) {
  const map = useMap();
  useEffect(() => {
    if (points.length === 0) return;
    // maxZoom stops a trailhead that sits on the spot zooming to the tiles'
    // limit, where there is nothing left to see around it.
    map.fitBounds(latLngBounds(points), { padding: [28, 28], maxZoom: 17 });
  }, [map, points]);
  return null;
}

function ClickToAdd({ onMapClick }: { onMapClick: (lat: number, lon: number) => void }) {
  useMapEvents({ click: e => onMapClick(e.latlng.lat, e.latlng.lng) });
  return null;
}

export default function RouteMap({ trailhead, spot, path, draft, onMapClick }: RouteMapProps) {
  const [thLat, thLon] = trailhead;
  const [spotLat, spotLon] = spot;
  // Refitted when the preview changes, not on every drawn point: jumping the
  // view under the cursor while someone is placing points loses their place.
  const fit = useMemo<LatLngTuple[]>(
    () => [[thLat, thLon], [spotLat, spotLon], ...path],
    [thLat, thLon, spotLat, spotLon, path],
  );

  return (
    <MapContainer
      center={[thLat, thLon]}
      zoom={14}
      style={{ height: 320, borderRadius: 'var(--radius-sm)', cursor: onMapClick ? 'crosshair' : undefined }}
    >
      {/* The page sends no Referer at all (public/_headers), and the
          OpenStreetMap tile policy asks browser apps to send one: tiles
          without it can be blocked. This gives the tiles alone the
          dashboard's origin, never a path. */}
      <TileLayer
        url="https://tile.openstreetmap.org/{z}/{x}/{y}.png"
        attribution='&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors'
        maxZoom={19}
        referrerPolicy="strict-origin-when-cross-origin"
      />
      <FitTo points={fit} />
      {onMapClick && <ClickToAdd onMapClick={onMapClick} />}
      {path.length > 1 && <Polyline positions={path} pathOptions={{ color: ACCENT, weight: 4 }} />}
      {draft && draft.length > 0 && (
        <Polyline positions={draft} pathOptions={{ color: DRAFT, weight: 3, dashArray: '6 6' }} />
      )}
      {draft?.map((p, i) => (
        <CircleMarker key={i} center={p} radius={4} pathOptions={{ color: DRAFT, fillOpacity: 1 }} />
      ))}
      <CircleMarker center={[thLat, thLon]} radius={8} pathOptions={{ color: '#fff', weight: 2, fillColor: TRAILHEAD, fillOpacity: 1 }}>
        <Tooltip>Trailhead</Tooltip>
      </CircleMarker>
      <CircleMarker center={[spotLat, spotLon]} radius={8} pathOptions={{ color: '#fff', weight: 2, fillColor: SPOT, fillOpacity: 1 }}>
        <Tooltip>Spot</Tooltip>
      </CircleMarker>
    </MapContainer>
  );
}
