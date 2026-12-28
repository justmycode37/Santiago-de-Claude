// Makes the engine's answers of the example trips anew and says what changed (shared/example-trips/README.md).
//   npm run examples -- make [--engine "path/to/kante serve --data path/to/data"] [example…]
//   npm run examples -- draft [example…]     what the website shows of the stored answers; written down only where an example has no "shows" yet
//   npm run examples -- accept <example…>    writes down what the website shows now as what every app must show; read the change first (draft)
//   npm run examples -- own [example…]       writes down what only Android says ("*" in known-differences.json), from what its test last showed (apps/android/app/build/example-trips)
//   npm run examples -- place "Thun" …       a place as an example has it
import { realFetch, realTimeout } from './real.mts';
import { spawn, type ChildProcess } from 'node:child_process';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { create, fromBinary, toBinary, toJson, type DescMessage, type MessageShape } from '@bufbuild/protobuf';
import { ConnectError } from '@connectrpc/connect';
import {
  LiveState,
  PlanRequestSchema,
  PlanResponseSchema,
  RefreshResponseSchema,
  TripSchema,
} from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import type { PlanRequest, PlanResponse, RefreshResponse, StopCall, Trip } from '../../apps/web/src/kante-api.ts';
import { swissHm } from '../../apps/web/src/swiss-time.ts';
import { ROOT } from '../../apps/web/tests/test-util.mts';
import { kanteClient } from '../lib.mts';
import {
  FOLDER,
  asHeld,
  differences,
  fits,
  known,
  names,
  ownPlaces,
  plans,
  read,
  refusal,
  seconds,
  shown,
  stored,
  type Example,
  type Refusal,
} from './shown.mts';

/** A made-up change to a train of the timetable, or an extra one. Stops by their names. */
interface Change {
  train: string;
  from: string;
  leaves: string;
  late?: number | Record<string, number>;
  cancelled?: boolean;
  skips?: string[];
  platforms?: Record<string, string>;
  extra?: { to: string; mode: string; stops: { stop: string; arrives?: string; leaves?: string; platform?: string }[] };
}
type Client = ReturnType<typeof kanteClient>;
const args = process.argv.slice(2),
  what = args.shift(),
  at = args.indexOf('--engine'),
  given = at < 0 ? '' : args.splice(at, 2)[1];
const COMMAND =
  given ||
  process.env.KANTE_EXAMPLES ||
  `${path.join(ROOT, 'engine/rust', 'target', 'release', 'kante')} serve --data ${path.join(ROOT, 'engine', 'data')}`;
const wait = (ms: number) => new Promise((r) => realTimeout(r, ms));
const plain = <D extends DescMessage>(s: D, m: MessageShape<D>) =>
  toJson(s, m, { alwaysEmitImplicit: false }) as object;

// ---- The engine, with made-up live data ----
const freePort = () =>
  new Promise<number>((r) => {
    const s = net.createServer().listen(0, '127.0.0.1', () => {
      const { port } = s.address() as net.AddressInfo;
      s.close(() => r(port));
    });
  });
let running: ChildProcess | null = null;
const stop = async () => {
  const p = running;
  running = null;
  if (p && p.exitCode == null)
    await new Promise((r) => {
      p.once('exit', r);
      p.stdin!.end();
      p.kill();
    });
};
process.on('exit', () => running?.kill());
/** Starts it on a port of its own; with `KANTE_RT_FILE` set it never asks for the real live data. */
async function start(siri: string, trips: number): Promise<Client> {
  await stop();
  const file = path.join(os.tmpdir(), `example-trips-${process.pid}.xml`),
    port = await freePort(),
    [cmd, ...rest] = COMMAND.split(' ');
  fs.writeFileSync(file, siri);
  let log = '';
  const p = (running = spawn(cmd, [...rest, '--bind', '127.0.0.1', '--port', String(port), '--app', 'none'], {
    stdio: ['pipe', 'pipe', 'pipe'],
    env: { ...process.env, KANTE_RT_FILE: file, WSLENV: `${process.env.WSLENV ?? ''}:KANTE_RT_FILE/p` },
  }));
  for (const s of [p.stdout!, p.stderr!])
    s.on('data', (d) => {
      log += d;
    });
  p.on('error', (e) => {
    log += e.message;
  });
  const k = kanteClient(`http://127.0.0.1:${port}`, undefined, realFetch);
  for (let n = 0; n < 240; n++) {
    if (p.exitCode != null || /ENOENT/.test(log)) break;
    if (!/listening on/.test(log)) {
      await wait(200);
      continue;
    }
    const rt = await k.getMeta({}).then(
      (m) => m.realtime,
      () => null,
    );
    if (rt?.updatedAt) {
      // (the file is read beside the start: an answer before that would have no delays)
      if ((rt.trips ?? 0) + (rt.extras ?? 0) !== trips)
        throw new Error(`${rt.trips} trains and ${rt.extras} extra ones have live data, not ${trips}:\n${log}`);
      return k;
    }
    await wait(500);
  }
  throw new Error(`the engine does not start (${COMMAND}):\n${log.slice(-2000)}`);
}
const xml = (s: string) => s.replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`),
  iso = (s: number) => new Date(s * 1000).toISOString().replace('.000', '');
interface Heard {
  ref: string;
  day: string;
  line: string;
  to: string;
  mode: string;
  cancelled: boolean;
  extra: boolean;
  calls: string[];
}
const siriOf = (
  all: Heard[],
  t: number,
) => `<?xml version="1.0" encoding="utf-8"?><Siri xmlns="http://www.siri.org.uk/siri" version="2.0"><ServiceDelivery><ResponseTimestamp>${iso(t)}</ResponseTimestamp><ProducerRef>examples</ProducerRef>
<EstimatedTimetableDelivery><ResponseTimestamp>${iso(t)}</ResponseTimestamp><EstimatedJourneyVersionFrame><RecordedAtTime>${iso(t)}</RecordedAtTime>
${all
  .map(
    (
      h,
    ) => `<EstimatedVehicleJourney><FramedVehicleJourneyRef><DataFrameRef>${h.day}</DataFrameRef><DatedVehicleJourneyRef>${xml(h.ref)}</DatedVehicleJourneyRef></FramedVehicleJourneyRef><VehicleMode>${h.mode}</VehicleMode>
<PublishedLineName>${xml(h.line)}</PublishedLineName><DestinationName>${xml(h.to)}</DestinationName>${h.extra ? '<ExtraJourney>true</ExtraJourney>' : ''}${h.cancelled ? '<Cancellation>true</Cancellation>' : ''}<Monitored>true</Monitored>
<EstimatedCalls>${h.calls.join('')}</EstimatedCalls><IsCompleteStopSequence>true</IsCompleteStopSequence></EstimatedVehicleJourney>`,
  )
  .join('\n')}
</EstimatedJourneyVersionFrame></EstimatedTimetableDelivery></ServiceDelivery></Siri>`;
const el = (name: string, v: string | number | null | undefined) =>
  v == null || v === '' ? '' : `<${name}>${typeof v === 'number' ? iso(v) : xml(v)}</${name}>`;
async function station(k: Client, name: string) {
  const s = (await k.search({ q: name, limit: 10 })).results.find((p) => p.name === name && p.id.startsWith('st:'));
  if (!s) throw new Error(`no stop is called ${name}`);
  return s;
}
/** What the live data has to say for it. `day`: of the example, "2027-01-12". */
async function heard(k: Client, c: Change, day: string): Promise<Heard> {
  const t = seconds(`${/^\d{4}-/.test(c.leaves) ? '' : `${day} `}${c.leaves}`),
    known = await station(k, c.from);
  if (c.extra) {
    const calls = await Promise.all(
      c.extra.stops.map(async (s, n) => {
        const st = await station(k, s.stop),
          q = (await k.departures({ at: { case: 'station', value: st.id }, time: t, limit: 60 })).quays.find(
            (x) => !s.platform || x.label === s.platform,
          );
        const [arr, dep] = [s.arrives, s.leaves].map((x) => (x ? seconds(`${day} ${x}`) : null));
        return `<EstimatedCall>${el('StopPointRef', q?.sloid || st.id.replace(/^st:(Parent)?/, ''))}<Order>${''}${n + 1}</Order>${el('AimedArrivalTime', arr)}${el('ExpectedArrivalTime', arr)}${el('AimedDepartureTime', dep)}${el('ExpectedDepartureTime', dep)}${el('DeparturePlatformName', s.platform)}</EstimatedCall>`;
      }),
    );
    return {
      ref: `example:${c.train}:${c.leaves}`.replace(/ /g, ''),
      day,
      line: c.train,
      to: c.extra.to,
      mode: c.extra.mode,
      cancelled: false,
      extra: true,
      calls,
    };
  }
  const board = await k.departures({ at: { case: 'station', value: known.id }, time: t - 60, limit: 200 });
  const dep = board.departures.find((d) => d.line?.name === c.train && (d.aimedDep ?? d.dep) === t);
  if (!dep)
    throw new Error(
      `no ${c.train} leaves ${c.from} at ${c.leaves}, only ${board.departures.map((d) => `${d.line?.name} ${swissHm((d.aimedDep ?? d.dep) * 1000)}`).join(', ')}`,
    );
  const trip = await k.getTrip({ id: dep.tripId, date: dep.serviceDate }),
    unknown = [
      ...Object.keys(typeof c.late === 'object' ? c.late : {}),
      ...(c.skips ?? []),
      ...Object.keys(c.platforms ?? {}),
    ].find((n) => !trip.calls.some((x) => x.quay?.stationName === n));
  if (unknown) throw new Error(`${c.train} does not stop at ${unknown}`);
  let late = typeof c.late === 'number' ? c.late : 0;
  const isHeard = c.late !== undefined;
  return {
    ref: trip.tripId,
    day: trip.serviceDate,
    line: trip.line!.name,
    to: trip.headsign,
    mode: 'rail',
    cancelled: !!c.cancelled,
    extra: false,
    calls: trip.calls.map((x: StopCall, n) => {
      const name = x.quay!.stationName,
        was = late;
      if (typeof c.late === 'object') late = c.late[name] ?? late;
      const [arr, leave] = [x.aimedArr, x.aimedDep],
        moved = c.platforms?.[name];
      // (the stop as a whole where the platform is another one: its own number would say it is the planned one)
      return (
        `<EstimatedCall>${el('StopPointRef', moved ? x.quay!.stationId.replace(/^st:(Parent)?/, '') : x.quay!.sloid)}<Order>${n + 1}</Order>${c.skips?.includes(name) ? '<Cancellation>true</Cancellation>' : ''}${el('AimedArrivalTime', arr)}${isHeard ? el('ExpectedArrivalTime', arr && arr + (c.late && typeof c.late === 'object' && name in c.late ? late : was) * 60) : ''}` +
        `${el('ArrivalPlatformName', moved ?? x.quay!.label)}${el('AimedDepartureTime', leave)}${isHeard ? el('ExpectedDepartureTime', leave && leave + late * 60) : ''}${el('DeparturePlatformName', moved ?? x.quay!.label)}</EstimatedCall>`
      );
    }),
  };
}

// ---- What there is to do ----
const only = () => {
  const all = names(),
    unknown = args.find((a) => !all.includes(a));
  if (unknown) throw new Error(`no example is called ${unknown}`);
  return args.length ? args : all;
};
const say = (title: string, list: string[]) => {
  if (list.length)
    console.log(
      `  ${title}\n${list
        .slice(0, 30)
        .map((l) => `    ${l}`)
        .join('\n')}${list.length > 30 ? `\n    … and ${list.length - 30} more` : ''}`,
    );
};
const write = (name: string, x: Example) =>
  fs.writeFileSync(
    path.join(FOLDER, name, 'example.json'),
    JSON.stringify(x, null, 2).replace(/\[\n\s+(-?[\d.]+),\n\s+(-?[\d.]+)\n\s+\]/g, '[$1, $2]') + '\n',
  );
/** As it is read back from its file: numbers with a point are shorter there. */
const stay = (q: PlanRequest) => fromBinary(PlanRequestSchema, toBinary(PlanRequestSchema, q));
async function make() {
  const all = names(),
    todo = only(),
    now = Math.floor(Date.now() / 1000),
    examples = new Map(all.map((n) => [n, read(n)]));
  let k = await start(siriOf([], now), 0);
  const meta = await k.getMeta({}),
    made = { timetable: meta.feedVersion, from: meta.validFrom, to: meta.validTo, examples: all },
    madeFile = path.join(FOLDER, 'made.json');
  const was = fs.existsSync(madeFile) ? (JSON.parse(fs.readFileSync(madeFile, 'utf8')) as typeof made) : null;
  if (was && was.timetable !== made.timetable)
    console.log(
      `Another timetable than last time: ${made.timetable}, not ${was.timetable}. Trains may leave at other times: look at each change below.`,
    );
  if (was && was.timetable !== made.timetable && todo.length < all.length)
    throw new Error('With another timetable all examples are to be made anew, not only some.');
  const live: Heard[] = [],
    later: Heard[] = [];
  for (const [name, x] of examples)
    try {
      for (const c of (x.live ?? []) as Change[]) live.push(await heard(k, c, x.now.slice(0, 10)));
      for (const c of (x.later?.live ?? []) as Change[]) later.push(await heard(k, c, x.now.slice(0, 10)));
    } catch (e) {
      throw new Error(`${name}: ${(e as Error).message}`);
    }
  const twice = [...live].find((h, n) => live.findIndex((o) => o.ref === h.ref && o.day === h.day) !== n);
  if (twice)
    throw new Error(`two examples change the same train, ${twice.line} on ${twice.day}: use another day for one`);
  k = await start(siriOf(live, now), live.length);
  const got = new Map<
    string,
    { asked: PlanRequest[]; answers: PlanResponse[]; news: Trip[]; fresh: RefreshResponse[]; refused?: Refusal }
  >();
  for (const name of todo) {
    const out = {
      asked: [] as PlanRequest[],
      answers: [] as PlanResponse[],
      news: [] as Trip[],
      fresh: [] as RefreshResponse[],
      refused: undefined as Refusal | undefined,
    };
    await plans(examples.get(name)!, async (q) => {
      try {
        const old = examples.get(name)!.engine === 'old',
          r = await k.plan(old ? create(PlanRequestSchema, { ...q, choose: undefined }) : q); // (an old server passes over what it does not know)
        if (old) for (const j of [...r.journeys, ...(r.walkOnly ? [r.walkOnly] : [])]) delete j.said;
        out.asked.push(stay(q));
        out.answers.push(create(PlanResponseSchema, { ...r, tookMs: 0 }));
        return structuredClone(r);
      } catch (e) {
        const { code, rawMessage: message } = ConnectError.from(e);
        if (code !== 3) throw new Error(`${name}: ${message}`);
        out.asked.push(stay(q));
        throw refusal((out.refused = { code, message }));
      }
    });
    const day = examples.get(name)!,
      other = out.answers
        .flatMap((a) => a.journeys)
        .flatMap((j) => j.legs)
        .find((l) => l.kind.case === 'ride' && l.kind.value.live !== LiveState.TIMETABLE);
    if (!day.live && other)
      throw new Error(
        `${name} has no live data, but a train of another example is in its answer: give that one a day of its own`,
      );
    got.set(name, out);
  }
  if (later.length) {
    const both = [...live.filter((h) => !later.some((l) => l.ref === h.ref && l.day === h.day)), ...later];
    k = await start(siriOf(both, now), both.length);
    for (const name of todo.filter((n) => examples.get(n)!.later)) {
      const o = got.get(name)!,
        asked = new Map(
          o.answers
            .flatMap((a) => a.journeys)
            .flatMap((j) => j.legs)
            .flatMap((l) =>
              l.kind.case === 'ride'
                ? [[`${l.kind.value.tripId} ${l.kind.value.serviceDate}`, l.kind.value] as const]
                : [],
            ),
        );
      // (only the trains with something new)
      for (const r of asked.values())
        if (later.some((h) => h.ref === r.tripId && h.day === r.serviceDate)) {
          const t = await k.getTrip({ id: r.tripId, date: r.serviceDate });
          delete t.position; // (where it is at this moment, by the clock of this computer)
          if (t.liveInfo) {
            delete t.liveInfo.ageS;
            delete t.liveInfo.updatedAt;
          }
          o.news.push(t);
        }
      const now = await k.refresh({ journeys: o.answers.flatMap((a) => a.journeys).map(asHeld) });
      o.fresh.push(create(RefreshResponseSchema, { said: now.said, realtime: now.realtime })); // (its trips: the news)
      if (!o.news.length) throw new Error(`${name}: no train of its trips has something new`);
    }
  }
  await stop();
  let changed = 0;
  for (const [name, o] of got) {
    const old = stored(name),
      dir = path.join(FOLDER, name),
      what: string[] = [];
    const compare = <D extends DescMessage>(kind: string, s: D, a: MessageShape<D>[], b: MessageShape<D>[]) => {
      for (let n = 0; n < Math.max(a.length, b.length); n++)
        what.push(
          ...differences(a[n] ? plain(s, a[n]) : null, b[n] ? plain(s, b[n]) : null).map((d) => `${kind} ${n + 1}${d}`),
        );
      fs.readdirSync(dir)
        .filter((f) => new RegExp(`^${kind}-\\d+\\.bin$`).test(f))
        .forEach((f) => fs.rmSync(path.join(dir, f)));
      b.forEach((m, n) => fs.writeFileSync(path.join(dir, `${kind}-${n + 1}.bin`), toBinary(s, m)));
    };
    compare('question', PlanRequestSchema, old.asked, o.asked);
    compare('answer', PlanResponseSchema, old.answers, o.answers);
    compare('news', TripSchema, old.news, o.news);
    compare('fresh', RefreshResponseSchema, old.fresh, o.fresh);
    what.push(...differences(old.refused, o.refused, 'refused'));
    fs.rmSync(path.join(dir, 'refused.json'), { force: true });
    if (o.refused) fs.writeFileSync(path.join(dir, 'refused.json'), JSON.stringify(o.refused, null, 2) + '\n');
    if (what.length) changed++;
    console.log(
      `${name}: ${!old.asked.length ? 'new' : what.length ? `${what.length} differences (before | now)` : 'as before'}`,
    );
    if (old.asked.length) say('', what);
  }
  fs.writeFileSync(madeFile, JSON.stringify(made, null, 2) + '\n');
  console.log(`\n${changed} of ${got.size} changed. What the website now shows of them:`);
  await draft(todo);
}
async function draft(todo: string[], accept = false) {
  for (const name of todo) {
    const x = read(name),
      got = await shown(x, stored(name));
    if (!x.shows || accept) {
      write(name, { ...x, shows: got });
      console.log(
        `${name}: written down${x.shows ? '' : ' for the first time'}. Read it: is this what every app must show?`,
      );
    } else say(`${name}: another thing than its "shows" (shows | now)`, differences(known(x, 'web'), got));
  }
}
function own(todo: string[]) {
  for (const name of todo) {
    const file = path.join(ROOT, 'apps/android', 'app', 'build', 'example-trips', `${name}.json`),
      x = read(name),
      own: Record<string, unknown> = {};
    if (!fs.existsSync(file)) {
      console.log(`${name}: Android's test has shown nothing of it`);
      continue;
    }
    const walk = (v: unknown, at: string): void => {
      if (v && typeof v === 'object')
        for (const [k, below] of Object.entries(v)) {
          const place = at ? `${at}.${k}` : k;
          if (ownPlaces('android').some((r) => fits(place, r))) own[place] = below;
          else walk(below, place);
        }
    };
    walk(JSON.parse(fs.readFileSync(file, 'utf8')), '');
    const { own: was, ...rest } = x,
      others = Object.fromEntries(Object.entries(was ?? {}).filter(([app]) => app !== 'android')),
      now = { ...others, ...(Object.keys(own).length && { android: own }) };
    say(`${name} (before | now)`, differences(was?.android ?? {}, own));
    write(name, Object.keys(now).length ? { ...rest, own: now } : rest);
  }
}
if (what === 'make') await make();
else if (what === 'own') own(only());
else if (what === 'draft') await draft(only());
else if (what === 'accept') {
  if (!args.length) throw new Error('which examples?');
  await draft(only(), true);
} else if (what === 'place') {
  const k = await start(siriOf([], Math.floor(Date.now() / 1000)), 0);
  for (const a of args)
    for (const p of (await k.search({ q: a, limit: 4 })).results)
      console.log(JSON.stringify({ name: p.name, at: [p.pos!.latE7 / 1e7, p.pos!.lonE7 / 1e7], id: p.id }));
} else throw new Error('make, draft, accept, own or place? (see the top of this file)');
await stop();
realTimeout(() => process.exit(), 200); // (at once, Node on Windows trips over connections still closing)
