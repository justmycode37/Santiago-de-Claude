// Does the engine have every train formation transport.opendata.ch's /v1/formation has? A parity run, for deciding
// whether the app's fallback to /v1/formation (src/train-formation.ts, formationFor) can go. docs/train-formation.md
//
//   node tools/formation_parity.mts [--engine URL] [--trains 2000] [--rate 24] [--out parity.json] [--skip earlier.json,…]
//
// It takes today's trains of the railways the Train Formation Service has from transport.opendata.ch's station boards
// (those leaving between 90 minutes ago and two hours from now: transport.opendata.ch has fetched their formation by
// then, so asking it does not make it fetch one early), and for each asks, one right after the other:
//   - transport.opendata.ch's /v1/formation, by the trip's id;
//   - the engine's GetFormation, by railway, day and number, at most `--rate` a minute (the engine allows itself 30, or
//     45 since the stop-based fallback; leave the app some).
// A miss is a train /v1/formation has coaches for and the engine has none. At both ends of the train (the first and
// the last stop /v1/formation has coaches at) the two are read as the app reads them (parseFormation,
// parseTripFormation) and compared: how many coaches, their classes and sectors in order (either way round: the
// engine's are in the formation's order, transport.opendata.ch's the front first in the direction the train leaves).
//
// --engine: the public engine by default; on the engine's host, http://127.0.0.1:<port> to measure a build not deployed
// yet. No key is needed here: the engine holds the service's key, transport.opendata.ch its own.
import fs from 'node:fs';
import { kanteClient } from './kante-client.mts';
import { parseFormation, parseTripFormation, type TrainCoach, type TripFormationStop } from '../src/train-formation.ts';
import type { Formation } from '../src/gen/kante/v1/engine_pb.js';

const arg = (name: string, def: string) => {
  const i = process.argv.indexOf('--' + name);
  return i > 0 && process.argv[i + 1] ? process.argv[i + 1] : def;
};
const ENGINE = arg('engine', 'https://kante.omniroute.app');
const WANT = Number(arg('trains', '2000'));
const RATE = Number(arg('rate', '24'));
const OUT = arg('out', '');
// a run's --out before: its trains are not asked again (a second run tops up the number)
// (several, with commas between)
const SKIP = new Set<string>(arg('skip', '').split(',').filter(Boolean)
  .flatMap((f) => (JSON.parse(fs.readFileSync(f, 'utf8')) as Row[]).map((r) => `${r.train.evu}/${r.train.date}/${r.train.number}`)));
const TAPI = 'https://transport.opendata.ch/v1/';
const AGENT = 'santiago-de-claude-tools/1.0 (formation parity)';

// transport.opendata.ch's operator names → the service's railway codes (its own list, transport_api/timetable/formation.py,
// and the two it leaves out: MBC and transN, which it found without coaches)
const EVU: [RegExp, string][] = [
  [/^SBB$/, 'SBBP'], [/^BLS/, 'BLSP'], [/^THURBO$/i, 'THURBO'], [/^RhB$/, 'RhB'], [/^SOB/, 'SOB'], [/^ZB$/, 'ZB'],
  [/^SZU$/, 'SZU'], [/^TPF/, 'TPF'], [/^OeBB$/, 'OeBB'], [/^VDBB$/, 'VDBB'], [/^MBC/, 'MBC'], [/^TRN|transN/i, 'TRN'],
];
const evuOf = (op: string) => EVU.find(([re]) => re.test(op))?.[1] ?? null;

// stations where the railways the service has run (hubs, and the ends of the smaller railways)
const STATIONS = [
  'Zürich HB', 'Bern', 'Basel SBB', 'Genève', 'Lausanne', 'Luzern', 'St. Gallen', 'Chur', 'Olten', 'Winterthur',
  'Biel/Bienne', 'Fribourg/Freiburg', 'Neuchâtel', 'Thun', 'Spiez', 'Brig', 'Visp', 'Interlaken Ost', 'Zug',
  'Arth-Goldau', 'Bellinzona', 'Lugano', 'Schaffhausen', 'Aarau', 'Baden', 'Rapperswil SG', 'Wädenswil',
  'Pfäffikon SZ', 'Herisau', 'Wattwil', 'Weinfelden', 'Frauenfeld', 'Romanshorn', 'Kreuzlingen', 'Wil SG', 'Sargans',
  'Landquart', 'Davos Platz', 'St. Moritz', 'Disentis/Mustér', 'Thusis', 'Klosters Platz', 'Engelberg', 'Stans',
  'Meiringen', 'Sarnen', 'Bulle', 'Romont FR', 'Palézieux', 'La Chaux-de-Fonds', 'Le Locle', 'Morges', 'Bière',
  'Oensingen', 'Balsthal', 'Zürich Selnau', 'Sihlwald', 'Burgdorf', 'Langenthal', 'Solothurn', 'Zweisimmen',
  'Montreux', 'Yverdon-les-Bains', 'Sion', 'Martigny', 'Delémont', 'Zürich Oerlikon', 'Zürich Stadelhofen', 'Uster',
  'Bülach', 'Lenzburg', 'Brugg AG', 'Langnau i.E.', 'Konolfingen', 'Murten/Morat', 'Payerne', 'Ilanz', 'Poschiavo',
  'Scuol-Tarasp', 'Samedan', 'Glarus', 'Ziegelbrücke', 'Einsiedeln', 'Arosa', 'Giswil', 'Lyss', 'Moutier',
  'Porrentruy', 'Nyon', 'Vevey', 'Aigle', 'Sierre/Siders', 'Locarno', 'Mendrisio', 'Liestal', 'Laufen', 'Frick',
  'Wohlen AG', 'Rotkreuz', 'Sursee', 'Huttwil', 'Belp', 'Schwarzenburg', 'Buttes', 'Châtel-St-Denis',
  'Broc-Fabrique', 'Affoltern am Albis', 'Meilen', 'Dietikon', 'Wetzikon ZH', 'Rorschach', 'Altstätten SG',
  'Stein am Rhein', 'Neuhausen', 'Koblenz', 'Zofingen', 'Langnau am Albis-Gattikon', 'Le Day', 'Les Brenets',
  'Les Ponts-de-Martel', 'Apples', 'Pontresina', 'Tirano', 'Erstfeld', 'Flüelen', 'Brunnen', 'Schwyz', 'Wolhusen',
  'Escholzmatt', 'Hasle-Rüegsau', 'Ramsei', 'Sumiswald-Grünen', 'Kerzers', 'Ins', 'Estavayer-le-Lac', 'Avenches',
];

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
async function getJson(url: string): Promise<{ status: number; json: any }> {
  for (let attempt = 0; ; attempt++) {
    try {
      const r = await fetch(url, { headers: { 'User-Agent': AGENT }, signal: AbortSignal.timeout(20_000) });
      const json = await r.json().catch(() => null);
      if (r.status >= 500 && attempt < 2) { await sleep(3000); continue; }
      return { status: r.status, json };
    } catch (e) {
      if (attempt >= 2) return { status: 0, json: null };
      await sleep(3000);
    }
  }
}
/** "2026-12-09 17:30" in Swiss time. */
const swiss = (ms: number) => {
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
    .formatToParts(new Date(ms)).map((x) => [x.type, x.value]));
  return { day: `${p.year}-${p.month}-${p.day}`, minute: `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}` };
};
/** Runs `fn` over `items`, `n` at a time. */
async function pool<T>(items: T[], n: number, fn: (x: T) => Promise<void>) {
  let i = 0;
  await Promise.all(Array.from({ length: n }, async () => { while (i < items.length) await fn(items[i++]); }));
}

interface Train { evu: string; operator: string; number: string; category: string; trip: string; date: string; dep: number; from: string }

// ---------------------------------------------------------------- the trains
async function collect(): Promise<Train[]> {
  const now = Date.now();
  const trains = new Map<string, Train>();
  const jobs = STATIONS.flatMap((s) => [-60, 0, 60].map((m) => ({ s, at: now + m * 60e3 })));
  const ops = new Map<string, number>();
  await pool(jobs, 4, async ({ s, at }) => {
    const q = new URLSearchParams({ station: s, datetime: swiss(at).minute, limit: '100' });
    q.append('transportations[]', 'train');
    const r = await getJson(TAPI + 'stationboard?' + q);
    for (const j of (r.json && r.json.stationboard) || []) {
      const dep = Date.parse(j.stop?.departure || '');
      if (!(dep >= now - 90 * 60e3 && dep <= now + 120 * 60e3)) continue;
      ops.set(j.operator, (ops.get(j.operator) || 0) + 1);
      const evu = evuOf(String(j.operator || ''));
      const number = String(j.name || '').replace(/^0+/, '');
      if (!evu || !/^\d{1,6}$/.test(number) || !j.trip?.id) continue;
      const date = j.trip.date || swiss(dep).day;
      const key = `${evu}/${date}/${number}`;
      if (SKIP.has(key)) continue;
      const had = trains.get(key);
      if (!had || dep < had.dep) trains.set(key, { evu, operator: j.operator, number, category: j.category || '', trip: j.trip.id, date, dep, from: s });
    }
  });
  console.error(`operators seen: ${[...ops].sort((a, b) => b[1] - a[1]).map(([o, n]) => `${o} ${n}`).join(', ')}`);
  return [...trains.values()].sort((a, b) => a.dep - b.dep);
}

// ---------------------------------------------------------------- comparing
type EngineGot = { formation: Formation } | { code: number; message: string };
const kante = kanteClient(ENGINE, AGENT);
let lastEngine = 0;
async function engineFormation(t: Train): Promise<EngineGot> {
  for (let attempt = 0; ; attempt++) {
    const wait = lastEngine + 60e3 / RATE - Date.now();
    if (wait > 0) await sleep(wait);
    lastEngine = Date.now();
    try {
      return { formation: await kante.getFormation({ evu: t.evu, date: t.date, train: t.number }) };
    } catch (e) {
      const code = (e as { code?: number }).code ?? -1, message = (e as { rawMessage?: string }).rawMessage || String(e);
      // out of requests for the minute (RESOURCE_EXHAUSTED 8, UNAVAILABLE 14, DEADLINE 4): asked again a bit later
      if ([4, 8, 14].includes(code) && attempt < 4) { await sleep(20_000); continue; }
      return { code, message };
    }
  }
}
const seats = (cs: TrainCoach[] | null) => (cs || []).filter((c) => c.kind !== 'loco' && c.kind !== 'other' && c.kind !== 'luggage');
const sig = (cs: TrainCoach[], f: (c: TrainCoach) => string) => cs.map(f).join(' ');
/** The same in order, or in the reverse order. */
const sameEitherWay = (a: string[], b: string[]) => a.join(' ') === b.join(' ') || a.join(' ') === [...b].reverse().join(' ');

interface EndCompare { uic: string; tapi: number; engine: number; count: boolean; classes: boolean; sectors: boolean; tapiSig?: string; engineSig?: string }
interface Row { train: Train; tapi: string; engine: string; miss: boolean; ends?: EndCompare[] }

function compareEnd(f: Formation, stops: TripFormationStop[], uic: string, arriving: boolean): EndCompare {
  const a = seats(parseTripFormation(stops, uic)), b = seats(parseFormation(f, uic, null, arriving));
  return {
    uic, tapi: a.length, engine: b.length, count: a.length === b.length,
    classes: sameEitherWay(a.map((c) => String(c.cls)), b.map((c) => String(c.cls))),
    // (transport.opendata.ch has one sector a coach, the engine every one it stands in: the one is among the others)
    sectors: a.length === b.length && [false, true].some((rev) => {
      const bb = rev ? [...b].reverse() : b;
      return a.every((c, i) => c.sectors.every((s) => bb[i].sectors.includes(s)));
    }),
    ...(a.length !== b.length || !sameEitherWay(a.map((c) => String(c.cls)), b.map((c) => String(c.cls)))
      ? { tapiSig: sig(a, (c) => `${c.cls}${c.sectors.join('')}`), engineSig: sig(b, (c) => `${c.cls}${c.sectors.join('')}`) } : {}),
  };
}

async function check(t: Train): Promise<Row> {
  const r = await getJson(TAPI + 'formation?' + new URLSearchParams({ id: t.trip, date: t.date }));
  const stops: TripFormationStop[] = r.json && Array.isArray(r.json.stops) ? r.json.stops : [];
  const withCoaches = stops.filter((s) => s.coaches && s.coaches.length);
  const tapi = r.status !== 200 ? `http ${r.status}` : withCoaches.length ? 'coaches' : String(r.json?.status || 'none');
  const e = await engineFormation(t);
  const engine = 'formation' in e ? (e.formation.vehicles.length ? 'coaches' : 'empty') : e.code === 5 ? 'none' : `error ${e.code} ${e.message}`;
  const row: Row = { train: t, tapi, engine, miss: tapi === 'coaches' && (engine === 'none' || engine === 'empty') };
  if (tapi === 'coaches' && 'formation' in e && e.formation.vehicles.length) {
    const first = withCoaches[0], last = withCoaches[withCoaches.length - 1];
    row.ends = [compareEnd(e.formation, stops, String(first.station?.id), false)];
    if (last !== first) row.ends.push(compareEnd(e.formation, stops, String(last.station?.id), true));
  }
  return row;
}

// ---------------------------------------------------------------- the run
const all = await collect();
const byEvu = new Map<string, Train[]>();
for (const t of all) byEvu.set(t.evu, [...(byEvu.get(t.evu) || []), t]);
console.error(`${all.length} trains: ${[...byEvu].map(([e, ts]) => `${e} ${ts.length}`).join(', ')}`);
// round the railways in turn (so that every railway's trains are in, and SBB's make up the number), in the order they leave
const sample = (() => {
  const queues = [...byEvu.values()].map((ts) => [...ts]);
  const out: Train[] = [];
  while (out.length < WANT && queues.some((q) => q.length)) for (const q of queues) if (q.length && out.length < WANT) out.push(q.shift()!);
  return out.sort((a, b) => a.dep - b.dep);
})();
console.error(`asking for ${sample.length} trains, ${RATE} a minute: about ${Math.ceil(sample.length / RATE)} minutes`);
const rows: Row[] = [];
const started = Date.now();
await pool(sample, 3, async (t) => {
  const row = await check(t);
  rows.push(row);
  if (row.miss) console.error(`  miss  ${t.evu} ${t.category} ${t.number} (${t.date}, ${t.trip})`);
  if (rows.length % 100 === 0) {
    console.error(`  ${rows.length}/${sample.length} in ${Math.round((Date.now() - started) / 60e3)} min, ${rows.filter((x) => x.miss).length} misses`);
    if (OUT) fs.writeFileSync(OUT, JSON.stringify(rows, null, 1));
  }
});
if (OUT) fs.writeFileSync(OUT, JSON.stringify(rows, null, 1));

// ---------------------------------------------------------------- the summary
const count = (f: (r: Row) => boolean) => rows.filter(f).length;
const ends = rows.flatMap((r) => r.ends || []);
const pct = (n: number, d: number) => (d ? `${n}/${d} (${(100 * n / d).toFixed(1)} %)` : '0/0');
console.log(`engine: ${ENGINE}`);
console.log(`trains: ${rows.length}`);
for (const [evu] of byEvu) {
  const rs = rows.filter((r) => r.train.evu === evu);
  if (!rs.length) continue;
  const c = (f: (r: Row) => boolean) => rs.filter(f).length;
  console.log(`  ${evu.padEnd(7)} ${String(rs.length).padStart(5)}  tapi coaches ${c((r) => r.tapi === 'coaches')}, engine coaches ${c((r) => r.engine === 'coaches')}, both ${c((r) => r.tapi === 'coaches' && r.engine === 'coaches')}, engine only ${c((r) => r.tapi !== 'coaches' && r.engine === 'coaches')}, misses ${c((r) => r.miss)}, engine errors ${c((r) => r.engine.startsWith('error'))}`);
}
console.log(`misses (tapi has coaches, engine none): ${count((r) => r.miss)}`);
console.log(`engine errors (not asked to the end): ${count((r) => r.engine.startsWith('error'))}`);
console.log(`ends compared: ${ends.length}; same number of coaches ${pct(ends.filter((e) => e.count).length, ends.length)}, same classes in order ${pct(ends.filter((e) => e.classes).length, ends.length)}, same sectors in order ${pct(ends.filter((e) => e.sectors).length, ends.length)}`);
for (const r of rows.filter((x) => x.miss)) console.log(`  miss ${r.train.evu} ${r.train.category} ${r.train.number} ${r.train.date} ${r.train.trip}`);
