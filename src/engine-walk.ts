import type { KanteFloorChange, KanteWalkDir } from './engine.ts';
import type { RoutedWalk } from './app/routing.ts';
import { factsOf } from './app/journey-notes.ts';
import { distKm, lengthKm } from './geo.ts';
import { named, namedIn } from './names.ts';
import { CoverKind, DoorKind, WalkKind, WalkStepKind, ll, lls, wordOf, type FlatterWay, type Walk } from './kante-api.ts';

/** The steps that change floor, and the word the page calls the way they do it by. */
const VERTICAL = new Map<WalkStepKind, { connector: string; up?: boolean }>([
  [WalkStepKind.STAIRS_UP, { connector: 'stairs', up: true }], [WalkStepKind.STAIRS_DOWN, { connector: 'stairs', up: false }],
  [WalkStepKind.ESCALATOR_UP, { connector: 'escalator', up: true }], [WalkStepKind.ESCALATOR_DOWN, { connector: 'escalator', up: false }],
  [WalkStepKind.RAMP_UP, { connector: 'ramp', up: true }], [WalkStepKind.RAMP_DOWN, { connector: 'ramp', up: false }],
  [WalkStepKind.LIFT, { connector: 'lift' }],
]);

/** A walk as the app keeps a routed one (RoutedWalk), from the engine's walk. Its guessed ends (approxStart /
 *  approxEnd) are its approxTo / approxFrom, and `approx` when all of it is a guess (walkParts()). */
export interface KanteRoutedWalk extends RoutedWalk { steps: null; dirs: KanteWalkDir[] }
/** The engine found no path: the straight line between the points, with the engine's time for it. */
export interface KanteStraightWalk extends RoutedWalk { steps: null; approx: true; noPath: true }
/** The engine's walk in the three fields a step keeps a routed walk in. */
export interface KanteWalkParts { lines: LngLat[][]; walks: KanteRoutedWalk[]; floors: KanteFloorChange[] }

// The engine's walking leg as the page keeps a routed walk: its line, metres, and written directions
// with the floor changes ({ kind, text, coords, from, to } as walkDirections() lists them).
export function walkParts(leg: Walk): KanteWalkParts {
  const coords = lls(leg.geometry);
  const floor = (x: number | null | undefined) => x ?? 0;
  const given = leg.levels.map((l) => l.level ?? null);
  const levels: (number | null)[] = given.length ? given.slice() : coords.map(() => null);
  // Its guessed ends (approxStart / approxEnd: across open ground, or out of a building through no known door):
  // points 0 … to and from … last. The routed part between them is r0 … r1; none (all of it guessed) when the
  // guesses meet, or when what is left between them neither goes anywhere nor changes floor (a lift is two points at
  // one place on two floors: routed). (A walk without a path, `approximate`, is all a guess.)
  const last = coords.length - 1, path = !leg.approximate;
  const to = path && leg.approxStart != null && leg.approxStart > 0 ? Math.min(leg.approxStart, last) : null;
  const from = path && leg.approxEnd != null && leg.approxEnd < last ? Math.max(leg.approxEnd, 0) : null;
  const r0 = to != null ? to : 0, r1 = from != null ? from : last;
  const floors = given.slice(r0, r1 + 1).filter((l) => l != null);
  const climbs = floors.some((l) => floor(l) !== floor(floors[0]))
    || (leg.steps || []).some((s) => s.from >= r0 && s.to <= r1 && s.toLevel != null && floor(s.toLevel) !== floor(s.level));
  const all = (to != null || from != null) && (r1 <= r0 || (!climbs && lengthKm(coords.slice(r0, r1 + 1)) * 1000 < 0.5));
  const dirs: KanteWalkDir[] = [];
  // the names in the engine's sentences: "… along Marktgasse", "Take the lift to Neuengasse", and the walk's ends
  // ("Walk about 390 m to Kramgasse 12", a walk it has no path for)
  const streets = [...(leg.steps || []).map((s) => s.name), leg.from?.name, leg.to?.name];
  (leg.steps || []).forEach((s) => {
    if (s.kind === WalkStepKind.ARRIVE) return; // the page ends the list with its own "Arrive at …"
    const v = VERTICAL.get(s.kind), vertical = !!v;
    const fromLevel = s.level ?? levels[s.from], toLevel = s.toLevel ?? levels[s.to];
    const change = vertical && toLevel != null && floor(toLevel) !== floor(fromLevel);
    const down = v?.up === false || (change && toLevel! < floor(fromLevel));
    const up = v?.up === true || (change && !down);
    const d: KanteWalkDir = { kind: down ? 'stairs-down' : up ? 'stairs-up' : !dirs.length ? 'depart' : 'walk', text: namedIn(s.text, streets),
      coords: coords.slice(Math.max(s.from, r0), Math.min(s.to, r1) + 1) }; // the engine's directions are of the routed part
    if (v) d.connector = v.connector;
    if (change) {
      d.from = floor(fromLevel); d.to = floor(toLevel);
      // The engine changes the reported floor halfway along a flight. Spread its rise over
      // the distance walked, including the intermediate vertices of a curved stair.
      const flight = coords.slice(s.from, s.to + 1), total = lengthKm(flight) * 1000;
      let walked = 0;
      for (let k = 0; k < flight.length; k++) {
        if (k) walked += distKm(flight[k - 1], flight[k]) * 1000;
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
  const dist = (leg.kind === WalkKind.TRANSFER || leg.officialMinS != null) && pathS > leg.durationS + 150 ? null : leg.distanceM;
  // its guessed ends, said as a guess, each over its own points ("Walk about 30 m where no way is mapped", "Then
  // about 60 m …"); all of it guessed: that one line instead of the engine's directions
  const about = (cs: LngLat[]) => `about ${Math.max(10, Math.round(lengthKm(cs) * 100) * 10)} m where no way is mapped`;
  if (all) dirs.splice(0, dirs.length, { kind: 'depart', text: `Walk ${about(coords)}`, coords });
  else {
    if (to != null) {
      if (dirs[0] && dirs[0].kind === 'depart') dirs[0].kind = 'walk';
      dirs.unshift({ kind: 'depart', text: `Walk ${about(coords.slice(0, to + 1))}`, coords: coords.slice(0, to + 1) });
    }
    if (from != null) dirs.push({ kind: 'walk', text: `Then ${about(coords.slice(from))}`, coords: coords.slice(from) });
  }
  // the building at the end: which door, or that none is step-free
  const door = leg.door ? { ll: ll(leg.door.pos), type: wordOf(DoorKind, leg.door.kind), addr: leg.door.addr || '' } : null;
  if (leg.noStepFreeDoor) dirs.push({ kind: 'walk', text: 'No step-free entrance is mapped for this building', coords: [] });
  if (door) dirs.push({ kind: 'walk', text: door.addr ? `In at the entrance, ${named(door.addr)}` : door.type === 'main' ? 'In at the main entrance' : 'In at the door marked on the map', coords: [door.ll] });
  // a change walked round a hill because there is time for it: said first
  if (leg.flatter && dirs.length) dirs.unshift({ kind: 'walk', text: flatterText(leg.flatter), coords: [] });
  const walk: KanteRoutedWalk = { coords, levels, steps: null, dist, dirs, net: true, door, facts: factsOf(leg), ...(leg.climbM ? { climb: leg.climbM } : {}),
    // the guessed ends (drawn dashed, not counted as progress along the walk: snapToTrip() in tracking.ts), and the
    // stretches under a roof
    approxTo: to, approxFrom: from, ...(all ? { approx: true } : {}),
    covered: (leg.covered || []).map((c) => ({ kind: wordOf(CoverKind, c.kind), from: c.from, to: c.to, coords: coords.slice(c.from, c.to + 1) })) };
  return { lines: [coords], walks: [walk],
    floors: dirs.filter((d) => d.from != null && d.coords.length).map((d) => ({ at: d.coords[0], from: d.from!, to: d.to!, connector: d.connector })) };
}
/** What a change walked the flatter way says about it: "There is time for a flatter way: 20 m less uphill, 1 min longer". */
function flatterText(f: FlatterWay) {
  const min = Math.round(f.extraS / 60);
  return `There is time for a flatter way: ${f.lessClimbM} m less uphill${min >= 1 ? `, ${min} min longer` : ''}`;
}
/** The engine's walk as routeWalk() keeps it; without a path (`approximate`), the straight line with its time, its
 *  metres and its written direction ("Walk about 390 m to …"). */
export function routed(leg: Walk): ((KanteRoutedWalk | KanteStraightWalk) & { floors: KanteFloorChange[] }) | null {
  const line = lls(leg.geometry);
  if (line.length < 2) return null;
  if (leg.approximate) return { coords: line, steps: null, dist: leg.distanceM, dirs: walkParts(leg).walks[0].dirs, approx: true, noPath: true, floors: [], walkS: leg.durationS, facts: factsOf(leg) };
  const p = walkParts(leg);
  return { ...p.walks[0], floors: p.floors, walkS: leg.durationS };
}
