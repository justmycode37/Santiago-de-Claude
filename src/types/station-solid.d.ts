declare var STATION3D_SOLID_INDEX: Record<string, { file: string }> | undefined;

type StationSolidXYZ = [x: number, y: number, z: number];
interface StationSolidSlab { level: number; z: number; rings: XY[][] }
interface StationSolidWall { level: number; z: number; line: XY[]; kind: 'wall' | 'edge' | 'rail' }
type StationSolidPinKind = 'shop' | 'food' | 'service' | 'toilets';
interface StationSolidRoom { level: number; z: number; ring: XY[]; name: string; kind: StationSolidPinKind | 'room'; height: number }
interface StationSolidPin { level: number; z: number; x: number; y: number; name: string; kind: StationSolidPinKind }

interface StationSolidSlopeConnector {
  kind: 'stairs' | 'escalator' | 'ramp';
  pts: StationSolidXYZ[];
  width: number;
  dir?: 'up' | 'down';
  levels: [min: number, max: number];
  steep?: true;
  steps?: number;
}
interface StationSolidElevator { kind: 'elevator'; xy: XY; zs: number[] }
type StationSolidConnector = StationSolidSlopeConnector | StationSolidElevator;

interface StationSolidTrack { z: number; line: XY[]; kind?: StationTrack['kind'] }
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
