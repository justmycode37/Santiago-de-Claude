import type { KanteFloorChange, KanteWalkDir } from './engine.ts';
import type { RoutedWalk } from './app/routing.ts';
import { factsOf } from './app/journey-notes.ts';
import { distKm, lengthKm } from './geo.ts';
import { CoverKind, DoorKind, WalkKind, WalkStepKind, ll, lls, wordOf, type Walk } from './kante-api.ts';
export interface KanteRoutedWalk extends RoutedWalk {
  steps: null;
  dirs: KanteWalkDir[];
}
export interface KanteStraightWalk extends RoutedWalk {
  steps: null;
  approx: true;
  noPath: true;
}
export interface KanteWalkParts {
  lines: LngLat[][];
  walks: KanteRoutedWalk[];
  floors: KanteFloorChange[];
}
const VERTICAL: Partial<Record<WalkStepKind, { connector: string; up?: boolean }>> = {
  [WalkStepKind.STAIRS_UP]: { connector: 'stairs', up: true },
  [WalkStepKind.STAIRS_DOWN]: { connector: 'stairs', up: false },
  [WalkStepKind.ESCALATOR_UP]: { connector: 'escalator', up: true },
  [WalkStepKind.ESCALATOR_DOWN]: { connector: 'escalator', up: false },
  [WalkStepKind.RAMP_UP]: { connector: 'ramp', up: true },
  [WalkStepKind.RAMP_DOWN]: { connector: 'ramp', up: false },
  [WalkStepKind.LIFT]: { connector: 'lift' },
};
export function walkParts(leg: Walk): KanteWalkParts {
  const coords = lls(leg.geometry),
    floor = (x: number | null | undefined) => x ?? 0;
  const given = leg.levels.map((l) => l.level ?? null),
    levels: (number | null)[] = given.length ? given.slice() : coords.map(() => null);
  const last = coords.length - 1,
    path = !leg.approximate;
  const to = path && leg.approxStart != null && leg.approxStart > 0 ? Math.min(leg.approxStart, last) : null;
  const from = path && leg.approxEnd != null && leg.approxEnd < last ? Math.max(leg.approxEnd, 0) : null;
  const r0 = to ?? 0,
    r1 = from ?? last,
    floors = given.slice(r0, r1 + 1).filter((l) => l != null);
  const climbs =
    floors.some((l) => floor(l) !== floor(floors[0])) ||
    (leg.steps || []).some(
      (s) => s.from >= r0 && s.to <= r1 && s.toLevel != null && floor(s.toLevel) !== floor(s.level),
    );
  const all =
    (to != null || from != null) && (r1 <= r0 || (!climbs && lengthKm(coords.slice(r0, r1 + 1)) * 1000 < 0.5));
  const dirs: KanteWalkDir[] = [];
  for (const s of leg.steps || []) {
    if (s.kind === WalkStepKind.ARRIVE) continue;
    const v = VERTICAL[s.kind],
      fromLevel = s.level ?? levels[s.from],
      toLevel = s.toLevel ?? levels[s.to];
    const change = !!v && toLevel != null && floor(toLevel) !== floor(fromLevel);
    const down = v?.up === false || (change && toLevel! < floor(fromLevel)),
      up = v?.up === true || (change && !down);
    const d: KanteWalkDir = {
      kind: down ? 'stairs-down' : up ? 'stairs-up' : !dirs.length ? 'depart' : 'walk',
      text: s.text,
      coords: coords.slice(Math.max(s.from, r0), Math.min(s.to, r1) + 1),
      ...(v ? { connector: v.connector } : {}),
      ...(change ? { from: floor(fromLevel), to: floor(toLevel) } : {}),
    };
    if (change) {
      const flight = coords.slice(s.from, s.to + 1),
        total = lengthKm(flight) * 1000;
      for (let k = 0, walked = 0; k < flight.length; k++) {
        if (k) walked += distKm(flight[k - 1], flight[k]) * 1000;
        levels[s.from + k] =
          k === flight.length - 1 ? d.to! : d.from! + (total ? walked / total : 0) * (d.to! - d.from!);
      }
    }
    if (!(s.to > s.from && d.coords.length < 2 && !change && (to != null || from != null))) dirs.push(d);
  }
  const pathS = (leg.steps || []).reduce((sum, s) => sum + (s.durS || 0), 0);
  const dist =
    (leg.kind === WalkKind.TRANSFER || leg.officialMinS != null) && pathS > leg.durationS + 150 ? null : leg.distanceM;
  const about = (cs: LngLat[]) => `about ${Math.max(10, Math.round(lengthKm(cs) * 100) * 10)} m where no way is mapped`;
  if (all) dirs.splice(0, dirs.length, { kind: 'depart', text: `Walk ${about(coords)}`, coords });
  else {
    if (to != null) {
      if (dirs[0]?.kind === 'depart') dirs[0].kind = 'walk';
      dirs.unshift({ kind: 'depart', text: `Walk ${about(coords.slice(0, to + 1))}`, coords: coords.slice(0, to + 1) });
    }
    if (from != null)
      dirs.push({ kind: 'walk', text: `Then ${about(coords.slice(from))}`, coords: coords.slice(from) });
  }
  const door = leg.door
    ? { ll: ll(leg.door.pos), type: wordOf(DoorKind, leg.door.kind), addr: leg.door.addr || '' }
    : null;
  if (leg.noStepFreeDoor)
    dirs.push({ kind: 'walk', text: 'No step-free entrance is mapped for this building', coords: [] });
  if (door)
    dirs.push({
      kind: 'walk',
      coords: [door.ll],
      text: door.addr
        ? `In at the entrance, ${door.addr}`
        : door.type === 'main'
          ? 'In at the main entrance'
          : 'In at the door marked on the map',
    });
  if (leg.flatter && dirs.length) {
    const min = Math.round(leg.flatter.extraS / 60);
    dirs.unshift({
      kind: 'walk',
      text: `There is time for a flatter way: ${leg.flatter.lessClimbM} m less uphill${min >= 1 ? `, ${min} min longer` : ''}`,
      coords: [],
    });
  }
  const walk: KanteRoutedWalk = {
    coords,
    levels,
    steps: null,
    dist,
    dirs,
    net: true,
    door,
    facts: factsOf(leg),
    ...(leg.climbM ? { climb: leg.climbM } : {}),
    approxTo: to,
    approxFrom: from,
    ...(all ? { approx: true } : {}),
    covered: (leg.covered || []).map((c) => ({
      kind: wordOf(CoverKind, c.kind),
      from: c.from,
      to: c.to,
      coords: coords.slice(c.from, c.to + 1),
    })),
  };
  const floorList = dirs
    .filter((d) => d.from != null && d.coords.length)
    .map((d) => ({ at: d.coords[0], from: d.from!, to: d.to!, connector: d.connector }));
  return { lines: [coords], walks: [walk], floors: floorList };
}
export function routed(leg: Walk): ((KanteRoutedWalk | KanteStraightWalk) & { floors: KanteFloorChange[] }) | null {
  const line = lls(leg.geometry),
    p = line.length < 2 ? null : walkParts(leg);
  return !p
    ? null
    : leg.approximate
      ? {
          coords: line,
          steps: null,
          dist: leg.distanceM,
          dirs: p.walks[0].dirs,
          approx: true,
          noPath: true,
          floors: [],
          walkS: leg.durationS,
          facts: factsOf(leg),
        }
      : { ...p.walks[0], floors: p.floors, walkS: leg.durationS };
}
