// Which vehicles run on which line, and what they are made of (vehicles3d/fleet.json, vehicles.json; apps/ios/docs/vehicles.md, VehicleRoster.swift).
// What is not known gets a neutral vehicle of its kind, never another operator's. Pure: tests/test_look_models.mts
import type { Line } from '../kante-api.ts';
import { makeOf, type Make } from '../live.ts';
import { rulesNow } from '../rules.ts';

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

export function lineNumber(name: string, category: string): string {
  return rulesNow()?.<string>('formation', { fleet: { number: [name, category] } }) ?? name;
}

type Notes = { lists: Record<'vehicles.json' | 'fleet.json', string> };
const AGAIN_MS = 30_000,
  json = async <T>(name: string, how: RequestInit = {}) => {
    const r = await fetch(new URL(`vehicles3d/${name}`, document.baseURI), how);
    return r.ok ? (r.json() as Promise<T>) : Promise.reject(new Error(`${name}: ${r.status}`));
  };
async function read() {
  const { lists } = await json<Notes>('index.json', { cache: 'no-cache' }),
    [list, table] = await Promise.all([
      json<{ cars: FleetCar[] }>(`vehicles.json?v=${lists['vehicles.json'].slice(0, 8)}`),
      json<FleetTable>(`fleet.json?v=${lists['fleet.json'].slice(0, 8)}`),
    ]);
  here = new Fleet(list.cars, table);
}
let here: Fleet | null = null,
  askedAt = -Infinity;
/** Those of this site, which are asked for as soon as one wants to know; null: not there yet. */
export function fleetNow(): Fleet | null {
  if (!here && performance.now() - askedAt > AGAIN_MS) {
    askedAt = performance.now();
    void read().catch((e: unknown) => console.warn('Which vehicle runs where:', e));
  }
  return here;
}

const place = ([lon, lat]: LngLat) => [lat, lon];
const release = new FinalizationRegistry<number>((id) => rulesNow()?.('formation', { fleet: { close: id } }));

export class Fleet {
  readonly cars: readonly FleetCar[];
  private readonly table: FleetTable;
  private roster?: number;
  private given = new Map<string, Make>();
  constructor(cars: FleetCar[], table: FleetTable) {
    [this.cars, this.table] = [cars, table];
  }
  private ask<T>(question: (id: number) => object): T | null {
    const ask = rulesNow();
    if (!ask) return null;
    if (this.roster == null) {
      const opened = ask<{ id: number } | null>('formation', {
        fleet: { open: [JSON.stringify({ cars: this.cars }), JSON.stringify(this.table)] },
      });
      if (!opened) return null;
      this.roster = opened.id;
      release.register(this, opened.id);
    }
    return ask<T>('formation', { fleet: question(this.roster) });
  }
  regions(at: LngLat | null | undefined): string[] {
    return at ? (this.ask<string[]>((id) => ({ regions: { id, at: place(at) } })) ?? []) : [];
  }
  names(line: Partial<Line>, regions: string[]): string[] {
    return this.ask<string[]>((roster) => ({ names: { roster, line, regions } })) ?? [];
  }
  formation(name: string): Make | null {
    return this.ask((id) => ({ formation: { id, name } }));
  }
  make(line: Partial<Line>, at: LngLat | null, trip: string): Make {
    const had = trip && this.given.get(trip);
    if (had) return had;
    const make = this.ask<Make>((roster) => ({ make: { line, at: at && place(at), trip, roster } }));
    if (!make) return makeOf(line);
    if (trip) {
      if (this.given.size > 3000) this.given = new Map([...this.given].slice(-1500));
      this.given.set(trip, make);
    }
    return make;
  }
}
