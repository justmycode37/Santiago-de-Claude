// Which coach to take, and by which doors: the rides of shared/fixtures/coach-plans.json, which the phones' tests read too.
import { readFileSync } from 'node:fs';
import { create } from '@bufbuild/protobuf';
import { Code } from '@connectrpc/connect';
import { FormationSchema } from '../src/gen/kante/v1/engine_pb.js';
import { loadRules } from '../src/rules.ts';
import { planCoach, type CoachEnd, type CoachPlan } from '../src/train-layout.ts';
import type { RideEnd, Station3DTrain, TrainEngine } from '../src/train-formation.ts';
import { eq, finish, loadStation, testAsync, withRules } from './test-util.mts';

type End = {
  station: string;
  uic: string;
  ref: string;
  sectors: string;
  walk: { position: [number, number] } | { uic: string; ref: string } | null;
};
type Said = { coach: string | null; idx: number; sector: string | null; seconds: number; nearest: string | null };
type Case = {
  name: string;
  class: 1 | 2;
  wheelchair: boolean;
  public: boolean;
  rides: { train: string | null; board: End; alight: End }[];
  plans: { board: Said; alight: Said | null }[];
};
type Vehicle = { evn: string; length: number; first: number; second: number; sectors: string[] };
type Fixture = { day: string; trains: Record<string, { stops: string[]; vehicles: Vehicle[] }>; cases: Case[] };

withRules();
await loadRules();
const FILE = new URL('../../../shared/fixtures/coach-plans.json', import.meta.url),
  all: Fixture = JSON.parse(readFileSync(FILE, 'utf8')),
  models: Record<string, StationModel> = {};
const formation = ({ stops, vehicles }: Fixture['trains'][string]) =>
  create(FormationSchema, {
    vehicles: vehicles.map((v, i) => ({
      position: i + 1,
      number: i + 1,
      evn: v.evn,
      lengthM: v.length,
      seatsFirst: v.first,
      seatsSecond: v.second,
      stops: stops.map((uic, k) => ({ uic, sectors: v.sectors[k] })),
    })),
  });
const end = ({ station, uic, ref, sectors, walk }: End): RideEnd => ({
  ...{ key: station, uic, ref, sectors, name: station, ll: null, heading: null },
  walk: walk && ('position' in walk ? { ll: [walk.position[1], walk.position[0]] } : { stop: walk }),
});
const said = (p: CoachPlan | null, e: CoachEnd | null | undefined): Said | null => {
  if (!p || !e) return null;
  return {
    coach: p.coach,
    idx: e.idx,
    sector: e.door?.sector ?? null,
    seconds: e.seconds!,
    nearest: p.nearest ?? null,
  };
};

for (const [n, c] of all.cases.entries())
  await testAsync(c.name, async () => {
    let asked = 0;
    const engine: TrainEngine = {
      base: 'x',
      formation: async (_evu, _day, number) => {
        asked++;
        const train = c.rides[Number(number) % 10].train;
        return train
          ? formation(all.trains[train])
          : Promise.reject(Object.assign(new Error('no such train'), { code: Code.NotFound }));
      },
    };
    const row = c.rides.map(
      (r, i): Station3DTrain => ({
        ...{ id: `${c.name} ${i}`, mode: 'train', role: 'board', through: true, publicTrip: c.public },
        ...{ number: String(10 * n + 10 + i), operator: 'SBB', category: 'IC', line: 'IC', headsign: '' },
        ...{ date: all.day, dep: null, uic: r.board.uic, ref: r.board.ref, sectors: r.board.sectors },
        board: end(r.board),
        alight: end(r.alight),
      }),
    );
    const ctx = {
      engine,
      loadModel: async (key: string) => (models[key] ??= loadStation(key + '.js')),
      cls: c.class,
      prefs: { wheelchair: c.wheelchair, date: all.day },
    };
    const plans = await Promise.all(
      row.map(async (t) => {
        const [on, off] = await Promise.all(
          (['board', 'alight'] as const).map((role) => planCoach({ ...t, role, chain: row }, ctx)),
        );
        return { board: said(on, on?.board), alight: said(off, off?.alight) };
      }),
    );
    if (process.env.SHOW_PLANS) return console.log(JSON.stringify(plans));
    eq(plans, c.plans);
    eq(asked, c.public ? row.length : 0, 'a private trip is not asked about');
  });
finish('coach_plans');
process.exit();
