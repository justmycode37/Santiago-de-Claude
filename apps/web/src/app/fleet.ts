// Which vehicles run on which line, and what they are made of (vehicles3d/fleet.json, vehicles.json; apps/ios/docs/vehicles.md, VehicleRoster.swift).
// What is not known gets a neutral vehicle of its kind, never another operator's. Pure: tests/test_look_models.mts
import { Mode, type Line } from '../kante-api.ts';
import { makeOf, type Look, type Make } from '../live.ts';
import { distKm } from '../geo.ts';

export interface FleetCar {
  id: string;
  length: number;
  width: number;
  height: number;
  cabs: boolean[];
  doors: number[];
  tone: string;
}
interface Formation {
  cars: [number, number][];
  gap: number;
  cabs: 1 | 2;
}
interface Rule {
  op?: string;
  mode?: string[];
  cat?: string[];
  line?: string[];
  in?: string[];
  use: string[];
}
export interface FleetTable {
  formations: Record<string, Formation>;
  operators: Record<string, string[]>;
  rules: Rule[];
  regions: Record<string, [number, number, number][]>;
}

const KINDS: Partial<Record<Mode, string>> = {
  [Mode.RAIL]: 'rail',
  [Mode.TRAM]: 'tram',
  [Mode.METRO]: 'metro',
  [Mode.FUNICULAR]: 'funicular',
  [Mode.RACK]: 'rack',
  [Mode.CABLEWAY]: 'cable',
  [Mode.LIFT]: 'cable',
  [Mode.BOAT]: 'boat',
};
/** The category of lifts. */
const LIFT = 'ASC',
  fold = (s: string) => s.trim().toLowerCase(),
  tight = (s: string) => s.toUpperCase().replace(/\s/g, '');
/** The number alone: "IC3" of the category IC is line 3, and so are "IC 3" and "3". */
export function lineNumber(name: string, category: string): string {
  const n = tight(name),
    c = tight(category);
  return c && n.startsWith(c) && n.length > c.length ? n.slice(c.length) : n;
}
/** The same for a trip after each start: FNV-1a over its bytes, as in the app. */
const sumOf = (s: string) =>
  new TextEncoder().encode(s).reduce((h, b) => Math.imul(h ^ b, 16777619) >>> 0, 2166136261) >>> 8;

export class Fleet {
  readonly cars: readonly FleetCar[];
  private readonly table: FleetTable;
  private readonly rules = new Map<string, Rule[]>();
  private readonly operators = new Map<string, string>();
  private readonly made = new Map<string, Make | null>();
  private readonly known = new Map<string, Make[]>();
  /** What each trip got: it keeps that, also where its line's number means another train. */
  private given = new Map<string, Make>();
  constructor(cars: FleetCar[], table: FleetTable) {
    [this.cars, this.table] = [cars, table];
    for (const r of table.rules)
      (this.rules.get(r.op ?? '') ?? this.rules.set(r.op ?? '', []).get(r.op ?? '')!).push(r);
    for (const [key, names] of Object.entries(table.operators)) for (const n of names) this.operators.set(fold(n), key);
  }
  regions(at: LngLat | null | undefined): string[] {
    return !at
      ? []
      : Object.entries(this.table.regions)
          .filter(([, all]) => all.some(([lat, lon, km]) => distKm(at, [lon, lat]) <= km))
          .map(([name]) => name);
  }
  /** The formations that run on a line, each as often as it is likely: its operator's, or neutral ones of that kind. */
  names(line: Partial<Line>, here: string[]): string[] {
    const kind = KINDS[line.mode ?? Mode.UNSPECIFIED] ?? 'bus',
      isLift = line.mode === Mode.LIFT,
      cat = isLift ? LIFT : (line.category || '').toUpperCase(),
      number = lineNumber(line.name || '', line.category || '');
    const fits = (r: Rule, k: string) =>
      (r.mode?.includes(k) ?? true) &&
      (r.cat?.includes(cat) ?? true) &&
      (r.line?.includes(number) ?? true) &&
      (r.in?.some((x) => here.includes(x)) ?? true);
    const own = (this.rules.get(this.operators.get(fold(line.operator || '')) ?? '-') ?? []).filter(
      (r) => !isLift || r.cat?.includes(LIFT),
    );
    // (a railway's rules are for its rack trains, too: the timetable calls the same trains now this, now that)
    const its =
      own.find((r) => fits(r, kind)) ?? (line.mode === Mode.RACK ? own.find((r) => fits(r, 'rail')) : undefined);
    return (its ?? this.rules.get('')?.find((r) => fits(r, kind)))?.use ?? [];
  }
  formation(name: string): Make | null {
    const had = this.made.get(name);
    if (had !== undefined) return had;
    const f = this.table.formations[name],
      all = (f?.cars ?? []).map(([n, turned]) => ({ n, car: this.cars[n], turned: !!turned }));
    let make: Make | null = null;
    if (all.length && all.every((c) => c.car)) {
      const cab = (c: (typeof all)[number], ahead: boolean) => !!c.car.cabs[ahead !== c.turned ? 1 : 0],
        doors: number[] = [];
      let at = 0;
      for (const c of all) {
        doors.push(...c.car.doors.map((d) => at + (c.turned ? c.car.length - d : d)));
        at += c.car.length + f.gap;
      }
      make = {
        parts: all.map((c) => c.car.length),
        width: Math.max(...all.map((c) => c.car.width)),
        cabs: f.cabs,
        gap: f.gap,
        rail: true,
        road: false,
        doors: doors.sort((a, b) => a - b),
        looks: all.map(
          (c, i): Look => ({
            car: c.n,
            turned: c.turned,
            width: c.car.width,
            height: c.car.height,
            // (one can walk on into the next: not where two trains are coupled nose to nose, nor from an engine)
            joined: !cab(c, true) && !(all[i + 1] && cab(all[i + 1], false)),
          }),
        ),
      };
    }
    this.made.set(name, make);
    return make;
  }
  /** `trip`: which of a line's vehicles it is, where it has several kinds: the same one gets the same each time. `at`: some lines' numbers are given in several regions. */
  make(line: Partial<Line>, at: LngLat | null, trip: string): Make {
    const had = trip ? this.given.get(trip) : undefined;
    if (had) return had;
    const here = this.regions(at),
      key = [line.mode, line.category, line.operator, line.name, here].join('|');
    let all = this.known.get(key);
    if (!all) {
      const plain = makeOf(line),
        own = this.names(line, here)
          .map((n) => this.formation(n))
          .filter((m) => m !== null);
      all = own.length
        ? own.map((m) => ({
            ...m,
            rail: plain.rail,
            road: plain.road,
            facesUp: line.mode === Mode.FUNICULAR && m.parts.length === 1,
            hangs: line.mode === Mode.CABLEWAY || line.mode === Mode.LIFT,
          }))
        : [plain];
      if (this.known.size > 500) this.known.clear();
      this.known.set(key, all);
    }
    const make = all[all.length === 1 ? 0 : sumOf(trip) % all.length];
    if (trip) {
      if (this.given.size > 3000) this.given = new Map([...this.given].slice(-1500));
      this.given.set(trip, make);
    }
    return make;
  }
}
