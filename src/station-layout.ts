interface RailLayout {
  name: string; origin: LngLat; bbox: StationModel['bbox']; levels: number[];
  slabs: [number, XY[][]][]; tracks: [number, XY[], string][];
  rooms: [number, XY[][], string, 'room' | 'roof' | 'building', number][];
  walls: [number, XY[], StationSolidWall['kind']][]; stairs: [number, number, XY[], 'stairs' | 'escalator'][];
  lifts: [XY, number[]][]; labels: [number, number, number, string, 'place'?][];
  evidence: string[]; officialSlabs?: number[]; outlineSources?: string[];
}
interface LayoutPack { built: string; stations: Record<string, RailLayout> }

export const isRailLayout = (key: string) => /^rail-85\d{5}$/.test(key);
declare const __STATION_LAYOUTS__: string | undefined;
const LAYOUTS = typeof __STATION_LAYOUTS__ === 'string' ? __STATION_LAYOUTS__ : 'stations3d/layouts';
const packs = new Map<string, Promise<LayoutPack>>();
const EVIDENCE_NOTES: [string, string][] = [
  ['outline', 'Mapped platform outlines'],
  ['kerb', 'Platform edges shown at schematic width'],
  ['axis', 'Mapped platform lines shown at schematic width'],
  ['length', 'ATLAS platform length · Position and width schematic'],
  ['paving', 'Trackside paving traced from aerial imagery · Platform boundary unknown'],
];

export async function loadRailLayout(key: string) {
  if (!isRailLayout(key)) throw new Error('Invalid station layout key');
  if (window.STATION3D?.[key] && window.STATION3D_SOLID?.[key]) return;
  const uic = key.slice(5);
  let req = packs.get(uic);
  if (!req) {
    req = fetch(`${LAYOUTS}/${uic}.json`).then(async (r) => {
      if (!r.ok) throw new Error('Could not load the station layout');
      return await r.json() as LayoutPack;
    }).catch((e) => { packs.delete(uic); throw e; });
    packs.set(uic, req);
  }
  const pack = await req, data = pack.stations[uic];
  if (!data) throw new Error('No layout for ' + uic);
  const z = (level: number) => level * 4.5, hasEv = (tag: string) => data.evidence.includes(tag);
  const attribution = [
    '© OpenStreetMap contributors (ODbL)', 'ATLAS · opentransportdata.swiss',
    ...(hasEv('paving') ? ['SWISSIMAGE · © swisstopo'] : []),
    ...(hasEv('survey') ? ['SBB Open Data · BehiG platform edges'] : []),
    ...(data.outlineSources ?? []),
  ];
  const common = { key, name: data.name, origin: data.origin, built: pack.built, levels: data.levels.map(id => ({ id, z: z(id), name: '' })), attribution };
  const model: StationModel = {
    ...common, bbox: data.bbox, uics: [uic],
    areas: [], tracks: [], connectors: [], shell: [], stops: [], entrances: [], pois: [], graph: { nodes: [], edges: [] },
  };
  const solid: StationSolid = {
    ...common, rooms: [], pins: [], shell: [], connectors: [],
    slabs: data.slabs.map(([level, rings]) => ({ level, z: z(level), rings })),
    walls: data.walls.map(([level, line, kind]) => ({ level, z: z(level), line, kind })),
    labels: data.labels.map(([level, x, y, text, kind]): StationSolidLabel => ({ x, y, z: z(level), text, kind: kind ?? 'platform' })),
    tracks: data.tracks.map(([level, line, railway]) => ({
      line, z: z(level) - (railway === 'tram' ? 0 : 1.1),
      kind: railway === 'narrow_gauge' || railway === 'tram' || railway === 'light_rail' ? railway : undefined,
    })),
  };
  for (const [level, [ring, ...holes], name, kind, height] of data.rooms) {
    if (kind === 'room') solid.rooms.push({ level, ring, name, height, z: z(level), kind });
    else solid.shell.push({ kind, ring, holes, name, base: kind === 'roof' ? z(level) + height - 0.35 : z(level), top: z(level) + height });
  }
  for (const [xy, stops] of data.lifts) solid.connectors.push({ kind: 'elevator', xy, zs: stops.map(z) });
  for (const [from, to, line, kind] of data.stairs) {
    const dists = [0];
    for (let i = 1; i < line.length; i++) dists.push(dists[i - 1] + Math.hypot(line[i][0] - line[i - 1][0], line[i][1] - line[i - 1][1]));
    const len = dists.at(-1)!;
    if (!len) continue;
    solid.connectors.push({
      kind, levels: [Math.min(from, to), Math.max(from, to)], width: 2,
      steps: kind === 'stairs' ? Math.max(2, Math.round(Math.abs(z(to) - z(from)) / 0.17)) : undefined,
      pts: line.map(([x, y], i) => [x, y, z(from + (to - from) * dists[i] / len)]),
    });
  }
  model.layoutNote = [
    EVIDENCE_NOTES.find(([tag]) => hasEv(tag))?.[1] ?? 'Platform outlines unavailable · Boarding locations shown',
    ...(data.outlineSources?.some(s => s.includes('swissTLM3D')) ? ['Includes swissTLM3D'] : []),
    'Heights are schematic',
    ...(hasEv('construction') ? ['Includes track mapped under construction'] : []),
  ].join(' · ');
  (window.STATION3D ||= {})[key] = model;
  (window.STATION3D_SOLID ||= {})[key] = solid;
}
