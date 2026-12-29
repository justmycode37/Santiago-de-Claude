// MapLibre GL JS controller and pure GeoJSON layer builders for routes, stops, and live vehicles.
import {
  Map as MlMap,
  NavigationControl,
  setWorkerUrl,
  type GeoJSONSource,
  type MapMouseEvent,
  type StyleSpecification,
} from 'maplibre-gl';
import { bboxOf, decodePath, ll, type LngLat } from './api.ts';
import { lineDisplayName, resolveLineColor } from './format.ts';
import type { BBox, Journey, RideLeg, StopCall, Trip, Vehicle, Walk } from './gen/kante/v1/engine_pb.js';

export interface RouteFeatureProps {
  kind: 'ride' | 'walk';
  color: string;
  label: string;
  cancelled: boolean;
}

export interface StopFeatureProps {
  name: string;
  role: 'endpoint' | 'transfer' | 'intermediate';
  color: string;
  stationId: string;
}

export interface VehicleFeatureProps {
  tripId: string;
  serviceDate: string;
  line: string;
  headsign: string;
  color: string;
  textColor: string;
  heading: number;
}

export interface FeatureCollection<G, P> {
  type: 'FeatureCollection';
  features: Array<{ type: 'Feature'; geometry: G; properties: P }>;
}

export interface LineStringGeom {
  type: 'LineString';
  coordinates: LngLat[];
}

export interface PointGeom {
  type: 'Point';
  coordinates: LngLat;
}

export type RouteCollection = FeatureCollection<LineStringGeom, RouteFeatureProps>;
export type StopCollection = FeatureCollection<PointGeom, StopFeatureProps>;
export type VehicleCollection = FeatureCollection<PointGeom, VehicleFeatureProps>;

export const SWITZERLAND_CENTER: LngLat = [8.2275, 46.8182];
export const SWITZERLAND_ZOOM = 7.5;

const EMPTY_ROUTES: RouteCollection = { type: 'FeatureCollection', features: [] };
const EMPTY_STOPS: StopCollection = { type: 'FeatureCollection', features: [] };
const EMPTY_VEHICLES: VehicleCollection = { type: 'FeatureCollection', features: [] };

function isValidCoord(pt: LngLat): boolean {
  return Number.isFinite(pt[0]) && Number.isFinite(pt[1]) && (pt[0] !== 0 || pt[1] !== 0);
}

function stopPoint(call: StopCall | undefined): LngLat | null {
  const pos = call?.quay?.pos;
  if (!pos) return null;
  const pt = ll(pos);
  return isValidCoord(pt) ? pt : null;
}

function rideCoordinates(ride: RideLeg): LngLat[] {
  if (ride.path) {
    const pts = decodePath(ride.path, 7);
    if (pts.length >= 2) return pts;
  }
  if (ride.geometry) {
    const pts = decodePath(ride.geometry, 7);
    if (pts.length >= 2) return pts;
  }
  const fallback: LngLat[] = [];
  for (const call of [ride.from, ...ride.intermediate, ride.to]) {
    const pt = stopPoint(call);
    if (pt) fallback.push(pt);
  }
  return fallback;
}

function walkCoordinates(walk: Walk): LngLat[] {
  if (walk.geometry) {
    const pts = decodePath(walk.geometry, 7);
    if (pts.length >= 2) return pts;
  }
  const pts: LngLat[] = [];
  if (walk.from?.pos) {
    const p = ll(walk.from.pos);
    if (isValidCoord(p)) pts.push(p);
  }
  if (walk.to?.pos) {
    const p = ll(walk.to.pos);
    if (isValidCoord(p)) pts.push(p);
  }
  return pts;
}

const lineFeat = (coordinates: LngLat[], properties: RouteFeatureProps) => ({
  type: 'Feature' as const,
  geometry: { type: 'LineString' as const, coordinates },
  properties,
});

const stopFeat = (coordinates: LngLat, properties: StopFeatureProps) => ({
  type: 'Feature' as const,
  geometry: { type: 'Point' as const, coordinates },
  properties,
});

export function buildJourneyGeoJson(journey: Journey | null): {
  routes: RouteCollection;
  stops: StopCollection;
  allPoints: LngLat[];
} {
  if (!journey) return { routes: EMPTY_ROUTES, stops: EMPTY_STOPS, allPoints: [] };

  const routes: RouteCollection = { type: 'FeatureCollection', features: [] };
  const stops: StopCollection = { type: 'FeatureCollection', features: [] };
  const allPoints: LngLat[] = [];
  const seen = new Set<string>();

  const pushStop = (pt: LngLat | null, name: string, role: StopFeatureProps['role'], color: string, stationId = '') => {
    if (!pt) return;
    const key = `${pt[0].toFixed(5)},${pt[1].toFixed(5)},${role}`;
    if (seen.has(key)) return;
    seen.add(key);
    allPoints.push(pt);
    stops.features.push(stopFeat(pt, { name, role, color, stationId }));
  };

  journey.legs.forEach((leg, idx) => {
    const isFirst = idx === 0;
    const isLast = idx === journey.legs.length - 1;
    if (leg.kind.case === 'ride') {
      const ride = leg.kind.value;
      const color = resolveLineColor(ride.line, ride.headsign).bg;
      const coords = rideCoordinates(ride);
      if (coords.length >= 2) {
        allPoints.push(...coords);
        routes.features.push(
          lineFeat(coords, { kind: 'ride', color, label: lineDisplayName(ride.line), cancelled: ride.cancelled }),
        );
      }
      const addCall = (c: StopCall | undefined, role: StopFeatureProps['role']) =>
        pushStop(stopPoint(c), c?.quay?.stationName ?? '', role, color, c?.quay?.stationId ?? '');
      addCall(ride.from, isFirst ? 'endpoint' : 'transfer');
      for (const mid of ride.intermediate) addCall(mid, 'intermediate');
      addCall(ride.to, isLast ? 'endpoint' : 'transfer');
    } else if (leg.kind.case === 'walk') {
      const walk = leg.kind.value;
      const coords = walkCoordinates(walk);
      if (coords.length >= 2) {
        allPoints.push(...coords);
        routes.features.push(lineFeat(coords, { kind: 'walk', color: '#64748B', label: '', cancelled: false }));
      }
      if (isFirst && walk.from?.pos) {
        const pt = ll(walk.from.pos);
        if (isValidCoord(pt)) pushStop(pt, walk.from.name, 'endpoint', '#0F172A');
      }
      if (isLast && walk.to?.pos) {
        const pt = ll(walk.to.pos);
        if (isValidCoord(pt)) pushStop(pt, walk.to.name, 'endpoint', '#0F172A');
      }
    }
  });
  return { routes, stops, allPoints };
}

export function buildTripGeoJson(trip: Trip | null): {
  routes: RouteCollection;
  stops: StopCollection;
  allPoints: LngLat[];
} {
  if (!trip) return { routes: EMPTY_ROUTES, stops: EMPTY_STOPS, allPoints: [] };

  const color = resolveLineColor(trip.line, trip.headsign).bg;
  let coords = trip.path ? decodePath(trip.path, 7) : [];
  if (coords.length < 2 && trip.geometry) coords = decodePath(trip.geometry, 7);
  if (coords.length < 2) coords = trip.calls.map(stopPoint).filter((pt): pt is LngLat => pt !== null);

  const routes: RouteCollection = {
    type: 'FeatureCollection',
    features:
      coords.length >= 2
        ? [lineFeat(coords, { kind: 'ride', color, label: lineDisplayName(trip.line), cancelled: trip.cancelled })]
        : [],
  };
  const stops: StopCollection = { type: 'FeatureCollection', features: [] };
  const allPoints: LngLat[] = [...coords];
  trip.calls.forEach((call, i) => {
    const pt = stopPoint(call);
    if (!pt) return;
    allPoints.push(pt);
    stops.features.push(
      stopFeat(pt, {
        name: call.quay?.stationName ?? '',
        role: i === 0 || i === trip.calls.length - 1 ? 'endpoint' : 'intermediate',
        color,
        stationId: call.quay?.stationId ?? '',
      }),
    );
  });
  return { routes, stops, allPoints };
}

export function buildVehiclesGeoJson(vehicles: readonly Vehicle[]): VehicleCollection {
  const features: VehicleCollection['features'] = [];
  for (const v of vehicles) {
    const raw = v.point ?? v.from;
    if (!raw) continue;
    const pt = ll(raw);
    if (!isValidCoord(pt)) continue;
    const colors = resolveLineColor(v.line, v.headsign);
    features.push({
      type: 'Feature',
      geometry: { type: 'Point', coordinates: pt },
      properties: {
        tripId: v.tripId,
        serviceDate: v.serviceDate,
        line: lineDisplayName(v.line),
        headsign: v.headsign,
        color: colors.bg,
        textColor: colors.fg,
        heading: v.heading ?? 0,
      },
    });
  }
  return { type: 'FeatureCollection', features };
}

export function computeBounds(points: readonly LngLat[]): [LngLat, LngLat] | null {
  let minLon = Infinity;
  let minLat = Infinity;
  let maxLon = -Infinity;
  let maxLat = -Infinity;

  for (const [lon, lat] of points) {
    if (!Number.isFinite(lon) || !Number.isFinite(lat)) continue;
    if (lon < minLon) minLon = lon;
    if (lat < minLat) minLat = lat;
    if (lon > maxLon) maxLon = lon;
    if (lat > maxLat) maxLat = lat;
  }

  if (!Number.isFinite(minLon)) return null;

  // Ensure non-zero bounding box for single-point features.
  if (maxLon - minLon < 1e-4) {
    minLon -= 0.002;
    maxLon += 0.002;
  }
  if (maxLat - minLat < 1e-4) {
    minLat -= 0.002;
    maxLat += 0.002;
  }

  return [
    [minLon, minLat],
    [maxLon, maxLat],
  ];
}

export function createBasemapStyle(theme: 'light' | 'dark'): StyleSpecification | string {
  if (theme === 'dark') return 'https://tiles.openfreemap.org/styles/dark';
  return {
    version: 8,
    sources: {
      basemap: {
        type: 'raster',
        tiles: ['https://tile.openstreetmap.org/{z}/{x}/{y}.png'],
        tileSize: 256,
        attribution: '© OpenStreetMap contributors',
      },
    },
    layers: [{ id: 'basemap-layer', type: 'raster', source: 'basemap', minzoom: 0, maxzoom: 19 }],
  };
}

export interface MapCallbacks {
  onMapClick?: (lat: number, lon: number) => void;
  onVehicleClick?: (tripId: string, serviceDate: string) => void;
  onMoveEnd?: () => void;
}

export class MapController {
  private map: MlMap | null = null;
  private ready = false;
  private theme: 'light' | 'dark';
  private lastRoutes: RouteCollection = EMPTY_ROUTES;
  private lastStops: StopCollection = EMPTY_STOPS;
  private lastVehicles: VehicleCollection = EMPTY_VEHICLES;
  private userLoc: { lat: number; lon: number } | null = null;
  private readonly callbacks: MapCallbacks;

  constructor(container: HTMLElement, theme: 'light' | 'dark', callbacks: MapCallbacks = {}) {
    this.theme = theme;
    this.callbacks = callbacks;

    try {
      if (typeof setWorkerUrl === 'function') {
        setWorkerUrl('./maplibre-gl-worker.mjs');
      }
      const map = new MlMap({
        container,
        style: createBasemapStyle(theme),
        center: SWITZERLAND_CENTER,
        zoom: SWITZERLAND_ZOOM,
        attributionControl: { compact: true },
      });
      this.map = map;
      map.addControl(new NavigationControl({ showCompass: true }), 'top-right');

      map.on('style.load', () => {
        this.ready = true;
        this.ensureLayers();
        this.syncAllSources();
      });

      map.on('click', (ev: MapMouseEvent) => {
        const vehFeatures = map.getLayer('vehicles-circle')
          ? map.queryRenderedFeatures(ev.point, { layers: ['vehicles-circle'] })
          : [];
        if (vehFeatures.length > 0 && this.callbacks.onVehicleClick) {
          const props = vehFeatures[0].properties as Record<string, string> | undefined;
          if (props?.tripId) {
            this.callbacks.onVehicleClick(props.tripId, props.serviceDate || '');
            return;
          }
        }
        this.callbacks.onMapClick?.(ev.lngLat.lat, ev.lngLat.lng);
      });

      map.on('moveend', () => {
        this.callbacks.onMoveEnd?.();
      });
    } catch {
      this.map = null;
    }
  }

  isAvailable(): boolean {
    return this.map !== null;
  }

  setTheme(theme: 'light' | 'dark'): void {
    if (this.theme === theme || !this.map) return;
    this.theme = theme;
    this.ready = false;
    this.map.setStyle(createBasemapStyle(theme));
  }

  setJourney(journey: Journey | null, fit = true): void {
    const data = buildJourneyGeoJson(journey);
    this.lastRoutes = data.routes;
    this.lastStops = data.stops;
    this.syncAllSources();
    if (fit && data.allPoints.length > 0) {
      this.fitPoints(data.allPoints);
    }
  }

  setTrip(trip: Trip | null, fit = true): void {
    const data = buildTripGeoJson(trip);
    this.lastRoutes = data.routes;
    this.lastStops = data.stops;
    this.syncAllSources();
    if (fit && data.allPoints.length > 0) {
      this.fitPoints(data.allPoints);
    }
  }

  setVehicles(vehicles: readonly Vehicle[]): void {
    this.lastVehicles = buildVehiclesGeoJson(vehicles);
    this.syncSource('vehicles', this.lastVehicles);
  }

  setUserLocation(loc: { lat: number; lon: number } | null): void {
    this.userLoc = loc;
    this.syncUserSource();
  }

  centerOn(lat: number, lon: number, zoom = 14): void {
    this.map?.easeTo({ center: [lon, lat], zoom, duration: 450 });
  }

  getZoom(): number {
    return this.map?.getZoom() ?? SWITZERLAND_ZOOM;
  }

  getViewportBBox(): BBox | null {
    if (!this.map) return null;
    const b = this.map.getBounds();
    return bboxOf(b.getSouth(), b.getWest(), b.getNorth(), b.getEast());
  }

  resize(): void {
    this.map?.resize();
  }

  destroy(): void {
    this.map?.remove();
    this.map = null;
    this.ready = false;
  }

  private fitPoints(points: readonly LngLat[]): void {
    if (!this.map) return;
    const bounds = computeBounds(points);
    if (!bounds) return;
    this.map.fitBounds(bounds, { padding: 64, maxZoom: 15, duration: 500 });
  }

  private ensureLayers(): void {
    const map = this.map;
    if (!map) return;

    const addSource = (id: string, data: unknown) => {
      if (!map.getSource(id)) {
        map.addSource(id, { type: 'geojson', data } as Parameters<MlMap['addSource']>[1]);
      }
    };
    const addLayer = (spec: Parameters<MlMap['addLayer']>[0]) => {
      if (!map.getLayer(spec.id)) map.addLayer(spec);
    };

    addSource('routes', this.lastRoutes);
    addSource('stops', this.lastStops);
    addSource('vehicles', this.lastVehicles);
    addSource('user-loc', { type: 'FeatureCollection', features: [] });

    addLayer({
      id: 'route-walk',
      type: 'line',
      source: 'routes',
      filter: ['==', ['get', 'kind'], 'walk'],
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': ['get', 'color'], 'line-width': 4, 'line-dasharray': [1.5, 1.5] },
    });
    addLayer({
      id: 'route-ride-casing',
      type: 'line',
      source: 'routes',
      filter: ['==', ['get', 'kind'], 'ride'],
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': this.theme === 'dark' ? '#0F172A' : '#FFFFFF', 'line-width': 8 },
    });
    addLayer({
      id: 'route-ride',
      type: 'line',
      source: 'routes',
      filter: ['==', ['get', 'kind'], 'ride'],
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': ['get', 'color'],
        'line-width': 5,
        'line-opacity': ['case', ['get', 'cancelled'], 0.45, 0.95],
      },
    });
    addLayer({
      id: 'stops-circle',
      type: 'circle',
      source: 'stops',
      paint: {
        'circle-radius': ['match', ['get', 'role'], 'endpoint', 7, 'transfer', 6, 4],
        'circle-color': '#FFFFFF',
        'circle-stroke-color': ['get', 'color'],
        'circle-stroke-width': ['match', ['get', 'role'], 'intermediate', 2, 3],
      },
    });
    addLayer({
      id: 'vehicles-circle',
      type: 'circle',
      source: 'vehicles',
      paint: {
        'circle-radius': 8,
        'circle-color': ['get', 'color'],
        'circle-stroke-color': '#FFFFFF',
        'circle-stroke-width': 2,
      },
    });
    addLayer({
      id: 'user-loc-dot',
      type: 'circle',
      source: 'user-loc',
      paint: {
        'circle-radius': 7,
        'circle-color': '#2563EB',
        'circle-stroke-color': '#FFFFFF',
        'circle-stroke-width': 3,
      },
    });
  }

  private syncSource(id: string, data: unknown): void {
    if (!this.map || !this.ready) return;
    const src = this.map.getSource(id) as GeoJSONSource | undefined;
    src?.setData(data as Parameters<GeoJSONSource['setData']>[0]);
  }

  private syncUserSource(): void {
    const data = this.userLoc
      ? {
          type: 'FeatureCollection',
          features: [
            {
              type: 'Feature',
              geometry: { type: 'Point', coordinates: [this.userLoc.lon, this.userLoc.lat] },
              properties: {},
            },
          ],
        }
      : { type: 'FeatureCollection', features: [] };
    this.syncSource('user-loc', data);
  }

  private syncAllSources(): void {
    this.syncSource('routes', this.lastRoutes);
    this.syncSource('stops', this.lastStops);
    this.syncSource('vehicles', this.lastVehicles);
    this.syncUserSource();
  }
}
