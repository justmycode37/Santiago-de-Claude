type PlatformModeCode = 't' | 'm' | 'b' | 's' | 'c';
type PlatformDataEdge = [lonE5: number, latE5: number, ref?: string, bearing?: number | null, level?: number | null, src?: 'o' | 'b' | 's' | 'ob' | ''];
type PlatformDataStop = [name: string, mode: PlatformModeCode, edges: PlatformDataEdge[]];
interface PlatformData {
  tramMarks?: Record<string, Record<string, [lonE5: number, latE5: number]>>;
  sectors?: Record<string, [uic: string, ref: string, points: [string, number, number][]]>;
  date: string;
  stops: Record<string, PlatformDataStop>;
}
declare var PLATFORM_DATA: PlatformData | undefined;

declare var BERN_EVENTS: EventListing[] | undefined;
declare var SWISS_WORKSHOPS: EventListing[] | undefined;
declare var SWISS_EVENT_SERIES: EventSeries[] | undefined;
declare var COMMUNITY_PROGRAMMES: EventListing[] | undefined;

interface MapPlaceDetails {
  a?: string;
  h?: string;
  w?: 'yes' | 'limited' | 'no';
  tw?: 'yes' | 'limited' | 'no';
  f?: 'no' | 'yes' | 'mixed';
  pr?: string;
  ft?: string;
  p?: string;
  u?: string;
  l?: string;
  d?: string;
  k?: 'customers' | 'private' | 'permissive' | 'permit' | 'key' | 'wheelchair' | 'unsure';
  c?: 1;
  e?: 1;
  o?: string;
  s?: number;
}
type MapPlaceRow = [lon: number, lat: number, category: number, name: string | 0, details?: MapPlaceDetails];
interface MapPlaces {
  generated: string;
  sources: string[];
  cats: import('../map-layers.ts').PlaceClass[];
  items: MapPlaceRow[];
}
type MapPlaceTile = [key: string, west: number, south: number, east: number, north: number, count: number];
interface MapPlacesIndex {
  generated: string;
  version: string;
  about: string;
  sources: string[];
  cats: import('../map-layers.ts').PlaceClass[];
  tiles: MapPlaceTile[];
}
interface MapPlaceTileFile {
  v: string;
  x: number[];
  y: number[];
  c: number[];
  n: (string | 0)[];
  d: Partial<Record<keyof MapPlaceDetails, [rows: number[], values: unknown[]]>>;
}
