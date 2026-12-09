/** Display-only models from tools/build_station_layouts.py. The routing index contains the surveyed indoor models. */
interface RailLayout {
  name: string;
  origin: LngLat;
  bbox: StationModel['bbox'];
  levels: number[];
  slabs: [number, XY[][]][];
  tracks: [number, XY[], string][];
  rooms: [number, XY[][], string, 'room' | 'roof' | 'building', number][];
  walls: [number, XY[], StationSolidWall['kind']][];
  stairs: [number, number, XY[], 'stairs' | 'escalator'][];
  lifts: [XY, number[]][];
  labels: [number, number, number, string, 'place'?][];
  evidence: string[];
  /** Indices of rendered platform footprints checked by the offline kerb audit. */
  officialSlabs?: number[];
  outlineSources?: string[];
}

export const isRailLayout = (key: string) => /^rail-85\d{5}$/.test(key);
interface LayoutPack { built: string; stations: Record<string, RailLayout> }
/** By station: <the folder>/<uic>.json, a pack with only that station. The build makes them from the packs by the first
 *  five digits (stations3d/layouts/), in a folder named by their content (scripts/build.mts, NAMED_DIRS). */
declare const __STATION_LAYOUTS__: string | undefined;
const LAYOUTS = typeof __STATION_LAYOUTS__ === 'string' ? __STATION_LAYOUTS__ : 'stations3d/layouts';
const packs = new Map<string, Promise<LayoutPack>>();

export async function loadRailLayout(key: string) {
  if (!isRailLayout(key)) throw new Error('Invalid station layout key');
  if (window.STATION3D?.[key] && window.STATION3D_SOLID?.[key]) return;
  const uic = key.slice(5);
  let request = packs.get(uic);
  if (!request) {
    request = fetch(`${LAYOUTS}/${uic}.json`).then(async (r) => {
      if (!r.ok) throw new Error('Could not load the station layout');
      return await r.json() as LayoutPack;
    }).catch((e) => { packs.delete(uic); throw e; });
    packs.set(uic, request);
  }
  const pack = await request;
  const data = pack.stations[uic];
  if (!data) throw new Error('No layout for ' + uic);
  const z = (level: number) => level * 4.5;
  const levels = data.levels.map(id => ({ id, z: z(id), name: '' }));
  const attribution = ['© OpenStreetMap contributors (ODbL)', 'ATLAS · opentransportdata.swiss'];
  if (data.evidence.includes('paving')) attribution.push('SWISSIMAGE · © swisstopo');
  if (data.evidence.includes('survey')) attribution.push('SBB Open Data · BehiG platform edges');
  attribution.push(...(data.outlineSources ?? []));
  const common = { key, name: data.name, origin: data.origin, built: pack.built, levels, attribution };
  const model: StationModel = { ...common, bbox: data.bbox, uics: [uic], areas: [], tracks: [], connectors: [],
    shell: [], stops: [], entrances: [], pois: [], graph: { nodes: [], edges: [] } };
  const solid: StationSolid = { ...common, slabs: data.slabs.map(([level, rings]) => ({ level, z: z(level), rings })),
    walls: data.walls.map(([level, line, kind]) => ({ level, z: z(level), line, kind })),
    rooms: [], pins: [], shell: [], connectors: [], labels: [],
    tracks: data.tracks.map(([level, line, railway]) => ({ line, z: z(level) - (railway === 'tram' ? 0 : 1.1),
      kind: railway === 'narrow_gauge' || railway === 'tram' || railway === 'light_rail' ? railway : undefined })) };
  for (const [level, [ring, ...holes], name, kind, height] of data.rooms) {
    if (kind === 'room') solid.rooms.push({ level, ring, name, height, z: z(level), kind });
    else {
      const top = z(level) + height;
      solid.shell.push({ kind, ring, holes, name, base: kind === 'roof' ? top - 0.35 : z(level), top });
    }
  }
  for (const [xy, stops] of data.lifts) solid.connectors.push({ kind: 'elevator', xy, zs: stops.map(z) });
  for (const [from, to, line, kind] of data.stairs) {
    const distances = [0];
    for (let i = 1; i < line.length; i++) distances.push(distances[i - 1] + Math.hypot(line[i][0] - line[i - 1][0], line[i][1] - line[i - 1][1]));
    const length = distances.at(-1)!;
    if (!length) continue;
    solid.connectors.push({ kind, levels: [Math.min(from, to), Math.max(from, to)], width: 2,
      steps: kind === 'stairs' ? Math.max(2, Math.round(Math.abs(z(to) - z(from)) / .17)) : undefined,
      pts: line.map(([x, y], i) => [x, y, z(from + (to - from) * distances[i] / length)]) });
  }
  for (const [level, x, y, text, kind = 'platform'] of data.labels) solid.labels.push({ x, y, z: z(level), text, kind });
  model.layoutNote = data.evidence.includes('outline') ? 'Mapped platform outlines'
    : data.evidence.includes('kerb') ? 'Platform edges shown at schematic width'
    : data.evidence.includes('axis') ? 'Mapped platform lines shown at schematic width'
    : data.evidence.includes('length') ? 'ATLAS platform length · Position and width schematic'
    : data.evidence.includes('paving') ? 'Trackside paving traced from aerial imagery · Platform boundary unknown'
    : 'Platform outlines unavailable · Boarding locations shown';
  if (data.outlineSources?.some(source => source.includes('swissTLM3D'))) model.layoutNote += ' · Includes swissTLM3D';
  model.layoutNote += ' · Heights are schematic';
  if (data.evidence.includes('construction')) model.layoutNote += ' · Includes track mapped under construction';
  (window.STATION3D ||= {})[key] = model;
  (window.STATION3D_SOLID ||= {})[key] = solid;
}
