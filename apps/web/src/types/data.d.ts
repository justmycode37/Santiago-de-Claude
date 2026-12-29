type PlatformModeCode = 't' | 'm' | 'b' | 's' | 'c';
type PlatformDataEdge = [
  lonE5: number,
  latE5: number,
  ref?: string,
  bearing?: number | null,
  level?: number | null,
  src?: 'o' | 'b' | 's' | 'ob' | '',
];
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

interface EventListing {
  id: string;
  cat: 'language' | 'food' | 'legal' | 'jobs' | 'workshop' | 'community' | 'sport' | 'kids' | 'health';
  title: string;
  coordinates: LngLat;
  city: string;
  venue: string;
  when: string;
  through?: string;
  cost?: string;
  attendance?: string;
  about: string;
  audience: string;
  tags: string[];
  url: string;
  image?: string;
  imageSource?: string;
  areaOnly?: boolean;
}
interface EventSession {
  id: string;
  when: string;
  url: string;
  through?: string;
  cost?: string;
  attendance?: string;
}
type EventSeries = Omit<EventListing, keyof EventSession> & { sessions: EventSession[] };

type XY = [x: number, y: number];
type XYL = [x: number, y: number, level: number];
type LngLat = [lng: number, lat: number];
type KanteBbox = [w: number, s: number, e: number, n: number];
type StationMode = string;
type StationEdgeKind = 'walk' | 'stairs' | 'escalator' | 'ramp' | 'elevator';
interface StationClosure {
  from?: string;
  until?: string;
  note?: string;
}
interface StationNotice {
  text: string;
  from?: string;
  until?: string;
}
interface StationLevel {
  id: number;
  z: number;
  name: string;
  sh?: number;
}
interface StationTrack {
  level: number;
  line: XY[];
  ref?: string;
  kind?: 'narrow_gauge' | 'tram' | 'light_rail';
}
interface StationElevator {
  kind: 'elevator';
  xy: XY;
  levels: number[];
  closed?: StationClosure;
}
interface StationSlopeConnector {
  kind: 'stairs' | 'escalator' | 'ramp';
  line: XYL[];
  width: number;
  oneway?: 'up' | 'down';
  closed?: StationClosure;
}
type StationConnector = StationSlopeConnector | StationElevator;
interface StationArea {
  level: number;
  kind: 'platform' | 'floor' | 'room' | 'plaza';
  ring: XY[];
  holes?: XY[][];
  refs?: string[];
  name?: string;
  height?: number;
  derived?: boolean;
  closed?: StationClosure;
}
interface StationShell {
  kind: 'building' | 'roof' | 'deck';
  ring: XY[];
  holes?: XY[][];
  base: number;
  top: number;
  name?: string;
}
interface StationStop {
  uic: string;
  ref?: string;
  mode: StationMode;
  name: string;
  level: number;
  xy: XY;
  node: number;
  nodes: number[];
  closed?: StationClosure;
  note?: string;
  at?: XY;
}
interface StationSector {
  ref: string;
  name: string;
  xy: XY;
  node?: number;
  level?: number;
}
interface StationSectorSpan {
  ref: string;
  name: string;
  a: XY;
  b: XY;
  line?: XY[];
}
interface StationProp {
  kind: 'sector-sign' | 'clock' | 'ticket-machine' | 'meeting-point';
  xy: XY;
  level: number;
  ref?: string;
  name?: string;
  mount?: 'hang' | 'stand';
  heading?: number;
}
interface StationEntrance {
  name: string;
  level: number;
  xy: XY;
  node: number;
  closed?: StationClosure;
}
interface StationPoi {
  kind: 'tickets' | 'toilets' | 'info' | 'meeting-point' | 'lockers';
  name?: string;
  level: number;
  xy: XY;
}
interface StationEdge {
  a: number;
  b: number;
  kind: StationEdgeKind;
  len: number;
  oneway?: boolean;
  name?: string;
  outdoor?: boolean;
  covered?: boolean;
  wheelchair?: boolean;
  closed?: StationClosure;
  inferred?: boolean;
  incline?: number;
}
interface StationGraph {
  nodes: XYL[];
  edges: StationEdge[];
}
interface StationFloorSlab {
  level: number;
  rings: XY[][];
}
interface StationFloorBlock {
  level: number;
  ring: XY[];
}
interface StationFloorLine {
  level: number;
  line: XY[];
}
interface StationFloor {
  slabs: StationFloorSlab[];
  blocks: StationFloorBlock[];
  walls: StationFloorLine[];
  tracks: StationFloorLine[];
}
interface StationModel {
  layoutNote?: string;
  key: string;
  name: string;
  built: string;
  attribution: string[];
  notices?: StationNotice[];
  origin: LngLat;
  bbox: [minX: number, minY: number, maxX: number, maxY: number];
  uics: string[];
  levels: StationLevel[];
  areas: StationArea[];
  tracks: StationTrack[];
  connectors: StationConnector[];
  stops: StationStop[];
  sectors?: StationSector[];
  sectorSpans?: StationSectorSpan[];
  props?: StationProp[];
  entrances: StationEntrance[];
  pois: StationPoi[];
  graph: StationGraph;
  floor?: StationFloor;
}
declare var STATION_LAYOUT_IDS: string[] | undefined;
declare var STATION3D_INDEX: Record<string, string>;
declare var STATION3D: Record<string, StationModel> | undefined;
declare var STATION3D_SOLID_INDEX: Record<string, { file: string }> | undefined;

type StationSolidXYZ = [x: number, y: number, z: number];
type StationSolidPinKind = 'shop' | 'food' | 'service' | 'toilets';
interface StationSolidSlab {
  level: number;
  z: number;
  rings: XY[][];
}
interface StationSolidWall {
  level: number;
  z: number;
  line: XY[];
  kind: 'wall' | 'edge' | 'rail';
}
interface StationSolidRoom {
  level: number;
  z: number;
  ring: XY[];
  name: string;
  kind: StationSolidPinKind | 'room';
  height: number;
}
interface StationSolidPin {
  level: number;
  z: number;
  x: number;
  y: number;
  name: string;
  kind: StationSolidPinKind;
}
interface StationSolidSlopeConnector {
  kind: 'stairs' | 'escalator' | 'ramp';
  pts: StationSolidXYZ[];
  width: number;
  dir?: 'up' | 'down';
  levels: [min: number, max: number];
  steep?: true;
  steps?: number;
}
interface StationSolidElevator {
  kind: 'elevator';
  xy: XY;
  zs: number[];
}
type StationSolidConnector = StationSolidSlopeConnector | StationSolidElevator;
interface StationSolidTrack {
  z: number;
  line: XY[];
  kind?: StationTrack['kind'];
}
interface StationSolidLabel {
  kind: 'platform' | 'place' | 'sector' | 'entrance' | 'room';
  text: string;
  x: number;
  y: number;
  z: number;
  ref?: string;
}
interface StationSolidAv {
  walls: { level: number; line: XY[] }[];
  fills: { level: number; ring: XY[] }[];
  pillars: { level: number; ring: XY[]; top?: number }[];
  canopies: { level: number; ring: XY[]; top: number }[];
}
interface StationSolid {
  key: string;
  name: string;
  origin: LngLat;
  built: string;
  attribution: string[];
  levels: StationLevel[];
  slabs: StationSolidSlab[];
  walls: StationSolidWall[];
  rooms: StationSolidRoom[];
  pins: StationSolidPin[];
  connectors: StationSolidConnector[];
  tracks: StationSolidTrack[];
  trackBedDepths?: Record<number, number>;
  labels: StationSolidLabel[];
  shell: StationShell[];
  av?: StationSolidAv;
}
declare var STATION3D_SOLID: Record<string, StationSolid> | undefined;
declare var SOLID_READY: Promise<string>;
