type XY = [x: number, y: number];
type XYL = [x: number, y: number, level: number];
type LngLat = [lng: number, lat: number];
type KanteBbox = [w: number, s: number, e: number, n: number];

interface StationClosure { from?: string; until?: string; note?: string }
interface StationNotice { text: string; from?: string; until?: string }
interface StationLevel { id: number; z: number; name: string; sh?: number }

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

interface StationTrack { level: number; line: XY[]; ref?: string; kind?: 'narrow_gauge' | 'tram' | 'light_rail' }

interface StationSlopeConnector {
  kind: 'stairs' | 'escalator' | 'ramp';
  line: XYL[];
  width: number;
  oneway?: 'up' | 'down';
  closed?: StationClosure;
}
interface StationElevator { kind: 'elevator'; xy: XY; levels: number[]; closed?: StationClosure }
type StationConnector = StationSlopeConnector | StationElevator;

interface StationShell { kind: 'building' | 'roof' | 'deck'; ring: XY[]; holes?: XY[][]; base: number; top: number; name?: string }
interface StationShellMesh { name?: string; kind: 'building' | 'roof' | 'deck' | 'canopy'; positions: number[]; indices: number[] }

type StationMode = string;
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
interface StationSector { ref: string; name: string; xy: XY; node?: number; level?: number }
interface StationSectorSpan { ref: string; name: string; a: XY; b: XY; line?: XY[] }
interface StationProp {
  kind: 'sector-sign' | 'clock' | 'ticket-machine' | 'meeting-point';
  xy: XY;
  level: number;
  ref?: string;
  name?: string;
  mount?: 'hang' | 'stand';
  heading?: number;
}
interface StationEntrance { name: string; level: number; xy: XY; node: number; closed?: StationClosure }
interface StationPoi { kind: 'tickets' | 'toilets' | 'info' | 'meeting-point' | 'lockers'; name?: string; level: number; xy: XY }

type StationEdgeKind = 'walk' | 'stairs' | 'escalator' | 'ramp' | 'elevator';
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
interface StationGraph { nodes: XYL[]; edges: StationEdge[] }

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
  shell: StationShell[];
  shellMesh?: StationShellMesh[];
  stops: StationStop[];
  sectors?: StationSector[];
  sectorSpans?: StationSectorSpan[];
  props?: StationProp[];
  entrances: StationEntrance[];
  pois: StationPoi[];
  graph: StationGraph;
}

declare var STATION_LAYOUT_IDS: string[] | undefined;
declare var STATION3D_INDEX: Record<string, string>;
declare var STATION3D: Record<string, StationModel> | undefined;
