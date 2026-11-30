import { stationPieces } from './app/route-stations.ts';
import type { KanteFloorChange, KanteWalkDir } from './engine.ts';
import type { RoutedWalk } from './app/routing.ts';

/** A walk as the app keeps a routed one (RoutedWalk), from the engine's walk. Its guessed ends (approxStart /
 *  approxEnd) are its approxTo / approxFrom, and `approx` when all of it is a guess (walkParts()). */
export interface KanteRoutedWalk extends RoutedWalk { steps: null; dirs: KanteWalkDir[] }
/** The engine found no path: the straight line between the points, with the engine's time for it. */
export interface KanteStraightWalk extends RoutedWalk { steps: null; approx: true; noPath: true }
/** The engine's walk in the three fields a step keeps a routed walk in. */
export interface KanteWalkParts { lines: LngLat[][]; walks: KanteRoutedWalk[]; floors: KanteFloorChange[] }

// The engine's walking leg as the page keeps a routed walk: its line, metres, and written directions
// with the floor changes ({ kind, text, coords, from, to } as walkDirections() lists them).
export function walkParts(leg: KanteWalk): KanteWalkParts {
  const coords = leg.geometry;
  const floor = (x: number | null | undefined) => x ?? 0;
  const levels = leg.levels?.slice() || coords.map(() => null);
  // Its guessed ends (approxStart / approxEnd: across open ground, or out of a building through no known door):
  // points 0 … to and from … last. The routed part between them is r0 … r1; none (all of it guessed) when the
  // guesses meet, or when what is left between them neither goes anywhere nor changes floor (a lift is two points at
  // one place on two floors: routed). (A walk without a path, `approximate`, is all a guess.)
  const last = coords.length - 1, path = !leg.approximate;
  const to = path && leg.approxStart != null && leg.approxStart > 0 ? Math.min(leg.approxStart, last) : null;
  const from = path && leg.approxEnd != null && leg.approxEnd < last ? Math.max(leg.approxEnd, 0) : null;
  const r0 = to != null ? to : 0, r1 = from != null ? from : last;
  const floors = (leg.levels || []).slice(r0, r1 + 1).filter((l) => l != null);
  const climbs = floors.some((l) => floor(l) !== floor(floors[0]))
    || (leg.steps || []).some((s) => s.from >= r0 && s.to <= r1 && s.toLevel != null && floor(s.toLevel) !== floor(s.level));
  const all = (to != null || from != null) && (r1 <= r0 || (!climbs && metres(coords.slice(r0, r1 + 1)) < 0.5));
  const dirs: KanteWalkDir[] = [];
  (leg.steps || []).forEach((s) => {
    if (s.kind === 'arrive') return; // the page ends the list with its own "Arrive at …"
    const vertical = /^(stairs|escalator|ramp)-|^lift$/.test(s.kind);
    const fromLevel = s.level ?? levels[s.from], toLevel = s.toLevel ?? levels[s.to];
    const change = vertical && toLevel != null && floor(toLevel) !== floor(fromLevel);
    const down = /-down$/.test(s.kind) || (change && toLevel! < floor(fromLevel));
    const up = /-up$/.test(s.kind) || (change && !down);
    const d: KanteWalkDir = { kind: down ? 'stairs-down' : up ? 'stairs-up' : !dirs.length ? 'depart' : 'walk', text: s.text,
      coords: coords.slice(Math.max(s.from, r0), Math.min(s.to, r1) + 1) }; // the engine's directions are of the routed part
    if (vertical) d.connector = s.kind.split('-')[0];
    if (change) {
      d.from = floor(fromLevel); d.to = floor(toLevel);
      // The engine changes the reported floor halfway along a flight. Spread its rise over
      // the distance walked, including the intermediate vertices of a curved stair.
      const flight = coords.slice(s.from, s.to + 1), total = metres(flight);
      let walked = 0;
      for (let k = 0; k < flight.length; k++) {
        if (k) walked += metres([flight[k - 1], flight[k]]);
        levels[s.from + k] = k === flight.length - 1 ? d.to : d.from + (total ? walked / total : 0) * (d.to - d.from);
      }
    }
    // one that went somewhere, but only along a guess (none of its way left on the routed part): the guess says it
    if (s.to > s.from && d.coords.length < 2 && !change && (to != null || from != null)) return;
    dirs.push(d);
  });
  // A change is timed by the engine's footpath between the two platforms; the path drawn (the way this walker
  // prefers, between the platforms' registry points) can be far longer. Metres that contradict the minutes are
  // left out.
  const pathS = (leg.steps || []).reduce((sum, s) => sum + (s.durS || 0), 0);
  // (a change asked again comes as `direct`, with its minimum change time)
  const dist = (leg.kind === 'transfer' || leg.officialMinS != null) && pathS > leg.durationS + 150 ? null : leg.distanceM;
  // its guessed ends, said as a guess, each over its own points ("Walk about 30 m where no way is mapped", "Then
  // about 60 m …"); all of it guessed: that one line instead of the engine's directions
  const about = (cs: LngLat[]) => `about ${Math.max(10, Math.round(metres(cs) / 10) * 10)} m where no way is mapped`;
  if (all) dirs.splice(0, dirs.length, { kind: 'depart', text: `Walk ${about(coords)}`, coords });
  else {
    if (to != null) {
      if (dirs[0] && dirs[0].kind === 'depart') dirs[0].kind = 'walk';
      dirs.unshift({ kind: 'depart', text: `Walk ${about(coords.slice(0, to + 1))}`, coords: coords.slice(0, to + 1) });
    }
    if (from != null) dirs.push({ kind: 'walk', text: `Then ${about(coords.slice(from))}`, coords: coords.slice(from) });
  }
  // the building at the end: which door, or that none is step-free
  const door = leg.door ? { ll: [leg.door.lon, leg.door.lat] as LngLat, type: leg.door.kind, addr: leg.door.addr || '' } : null;
  if (leg.noStepFreeDoor) dirs.push({ kind: 'walk', text: 'No step-free entrance is mapped for this building', coords: [] });
  if (door) dirs.push({ kind: 'walk', text: door.addr ? `In at the entrance, ${door.addr}` : door.type === 'main' ? 'In at the main entrance' : 'In at the door marked on the map', coords: [door.ll] });
  // a change walked round a hill because there is time for it: said first
  if (leg.flatter && dirs.length) dirs.unshift({ kind: 'walk', text: flatterText(leg.flatter), coords: [] });
  const walk: KanteRoutedWalk = { coords, levels, steps: null, dist, dirs, net: true, door, ...(leg.climbM ? { climb: leg.climbM } : {}),
    // the guessed ends (drawn dashed, not counted as progress along the walk: snapToTrip() in tracking.ts), and the
    // stretches under a roof
    approxTo: to, approxFrom: from, ...(all ? { approx: true } : {}),
    covered: (leg.covered || []).map((c) => ({ kind: c.kind, from: c.from, to: c.to, coords: coords.slice(c.from, c.to + 1) })) };
  if (path && !all && dirs.some(d => d.connector === 'stairs' && d.coords.length >= 2)) {
    const origin = coords[r0], east = 111320 * Math.cos(origin[1] * Math.PI / 180);
    const points = coords.slice(r0, r1 + 1).map(([lon, lat], j): XYL =>
      [(lon - origin[0]) * east, (lat - origin[1]) * 110540, floor(levels[r0 + j])]);
    const steps: Parameters<typeof stationPieces>[1]['steps'] = [];
    let cursor = 0;
    for (const s of leg.steps || []) {
      const start = Math.max(cursor, s.from - r0), end = Math.min(points.length - 1, s.to - r0);
      if (end <= start) continue;
      const kind = s.kind.split('-')[0];
      if (!['stairs', 'ramp', 'escalator', 'lift'].includes(kind)) continue;
      if (start > cursor) steps.push({ from: cursor, to: start, kind: 'walk' });
      steps.push({ from: start, to: end, kind: kind === 'lift' ? 'elevator' : kind as 'stairs' | 'ramp' | 'escalator' });
      cursor = end;
    }
    if (cursor < points.length - 1) steps.push({ from: cursor, to: points.length - 1, kind: 'walk' });
    walk.stationPieces = stationPieces(origin, { points, steps }, level => level * 4.5);
    const offset = metres(coords.slice(0, r0 + 1));
    for (const piece of walk.stationPieces) piece.properties.metres += offset;
  }
  return { lines: [coords], walks: [walk],
    floors: dirs.filter((d) => d.from != null && d.coords.length).map((d) => ({ at: d.coords[0], from: d.from!, to: d.to!, connector: d.connector })) };
}
/** What a change walked the flatter way says about it: "There is time for a flatter way: 20 m less uphill, 1 min longer". */
function flatterText(f: { extraS: number; lessClimbM: number }) {
  const min = Math.round(f.extraS / 60);
  return `There is time for a flatter way: ${f.lessClimbM} m less uphill${min >= 1 ? `, ${min} min longer` : ''}`;
}
// Metres along a line (flat, fine over a walk)
function metres(cs: LngLat[]) {
  let m = 0;
  for (let i = 1; i < cs.length; i++) {
    const k = Math.cos(cs[i][1] * Math.PI / 180);
    m += Math.hypot((cs[i][0] - cs[i - 1][0]) * k, cs[i][1] - cs[i - 1][1]) * 111320;
  }
  return m;
}
// As routeWalk() keeps it: routed, or (no path found) the straight line with the engine's time for it all the same
/** The engine's walk as routeWalk() keeps it; without a path (`approximate`), the straight line with its time, its
 *  metres and its written direction ("Walk about 390 m to …"). */
export function routed(leg: KanteWalk): ((KanteRoutedWalk | KanteStraightWalk) & { floors: KanteFloorChange[] }) | null {
  if (!leg.geometry || leg.geometry.length < 2) return null;
  if (leg.approximate) return { coords: leg.geometry, steps: null, dist: leg.distanceM, dirs: walkParts(leg).walks[0].dirs, approx: true, noPath: true, floors: [], walkS: leg.durationS };
  const p = walkParts(leg);
  return { ...p.walks[0], floors: p.floors, walkS: leg.durationS };
}
