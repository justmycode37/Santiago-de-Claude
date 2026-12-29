// A station's plan (data/stations3d/layouts/) as a model and its solid: for the router (station-route.ts) and for the levels on the map (app/levels/), which read it in a worker.
import { cumLength } from './geom2d.ts';
export type LayoutPack = {
  built: string;
  stations: Record<
    string,
    {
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
      officialSlabs?: number[];
      outlineSources?: string[];
    }
  >;
};
const EVIDENCE_NOTES: [string, string][] = [
  ['outline', 'Mapped platform outlines'],
  ['kerb', 'Platform edges shown at schematic width'],
  ['axis', 'Mapped platform lines shown at schematic width'],
  ['length', 'ATLAS platform length · Position and width schematic'],
  ['paving', 'Trackside paving traced from aerial imagery · Platform boundary unknown'],
];
export function decodeLayout(pack: LayoutPack, uic: string): { model: StationModel; solid: StationSolid } {
  const data = pack.stations[uic],
    key = `rail-${uic}`;
  if (!data) throw new Error('No layout for ' + uic);
  const zAt = (level: number) => level * 4.5,
    hasEv = (tag: string) => data.evidence.includes(tag);
  const common = {
    key,
    name: data.name,
    origin: data.origin,
    built: pack.built,
    levels: data.levels.map((id) => ({ id, z: zAt(id), name: '' })),
    attribution: [
      '© OpenStreetMap contributors (ODbL)',
      'ATLAS · opentransportdata.swiss',
      ...(hasEv('paving') ? ['SWISSIMAGE · © swisstopo'] : []),
      ...(hasEv('survey') ? ['SBB Open Data · BehiG platform edges'] : []),
      ...(data.outlineSources ?? []),
    ],
  };
  const solid: StationSolid = {
    ...common,
    rooms: [],
    pins: [],
    shell: [],
    slabs: data.slabs.map(([level, rings]) => ({ level, z: zAt(level), rings })),
    walls: data.walls.map(([level, line, kind]) => ({ level, z: zAt(level), line, kind })),
    labels: data.labels.map(
      ([level, x, y, text, kind]): StationSolidLabel => ({ x, y, z: zAt(level), text, kind: kind ?? 'platform' }),
    ),
    tracks: data.tracks.map(([level, line, railway]) => ({
      line,
      z: zAt(level) - (railway === 'tram' ? 0 : 1.1),
      kind: railway === 'narrow_gauge' || railway === 'tram' || railway === 'light_rail' ? railway : undefined,
    })),
    connectors: [
      ...data.lifts.map(([xy, stops]) => ({ kind: 'elevator' as const, xy, zs: stops.map(zAt) })),
      ...data.stairs.flatMap(([from, to, line, kind]) => {
        const dArr = cumLength(line),
          len = dArr.at(-1)!;
        return len
          ? [
              {
                kind,
                levels: [Math.min(from, to), Math.max(from, to)] as [number, number],
                width: 2,
                steps: kind === 'stairs' ? Math.max(2, Math.round(Math.abs(zAt(to) - zAt(from)) / 0.17)) : undefined,
                pts: line.map(([x, y], i): [number, number, number] => [
                  x,
                  y,
                  zAt(from + ((to - from) * dArr[i]) / len),
                ]),
              },
            ]
          : [];
      }),
    ],
  };
  for (const [level, [ring, ...holes], name, kind, height] of data.rooms)
    if (kind === 'room') solid.rooms.push({ level, ring, name, height, z: zAt(level), kind });
    else
      solid.shell.push({
        kind,
        ring,
        holes,
        name,
        base: kind === 'roof' ? zAt(level) + height - 0.35 : zAt(level),
        top: zAt(level) + height,
      });
  const model: StationModel = {
    ...common,
    bbox: data.bbox,
    uics: [uic],
    areas: [],
    tracks: [],
    connectors: [],
    stops: [],
    entrances: [],
    pois: [],
    graph: { nodes: [], edges: [] },
    layoutNote: [
      EVIDENCE_NOTES.find(([tag]) => hasEv(tag))?.[1] ?? 'Platform outlines unavailable · Boarding locations shown',
      ...(data.outlineSources?.some((s) => s.includes('swissTLM3D')) ? ['Includes swissTLM3D'] : []),
      'Heights are schematic',
      ...(hasEv('construction') ? ['Includes track mapped under construction'] : []),
    ].join(' · '),
  };
  return { model, solid };
}
