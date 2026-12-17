// Parity check: engine GetFormation vs transport.opendata.ch /v1/formation (docs/train-formation.md).
// Usage: node tools/formation_parity.mts [--engine URL] [--trains 2000] [--rate 24] [--out parity.json] [--skip a.json,b.json]
import fs from 'node:fs';
import { groupBy, kanteClient, opt, sleep } from './lib.mts';
import { parseFormation, parseTripFormation, type TrainCoach, type TripFormationStop } from '../src/train-formation.ts';
import type { Formation } from '../src/gen/kante/v1/engine_pb.js';

const ENGINE = opt('--engine', 'https://kante.omniroute.app'), WANT = Number(opt('--trains', '2000'));
const RATE = Number(opt('--rate', '24')), OUT = opt('--out');
const SKIP = new Set(opt('--skip').split(',').filter(Boolean).flatMap((f) =>
  (JSON.parse(fs.readFileSync(f, 'utf8')) as Row[]).map((r) => `${r.train.evu}/${r.train.date}/${r.train.number}`),
));
const TAPI = 'https://transport.opendata.ch/v1/', AGENT = 'santiago-de-claude-tools/1.0 (formation parity)';
const EVU: [RegExp, string][] = [
  [/^SBB$/, 'SBBP'], [/^BLS/, 'BLSP'], [/^THURBO$/i, 'THURBO'], [/^RhB$/, 'RhB'], [/^SOB/, 'SOB'], [/^ZB$/, 'ZB'],
  [/^SZU$/, 'SZU'], [/^TPF/, 'TPF'], [/^OeBB$/, 'OeBB'], [/^VDBB$/, 'VDBB'], [/^MBC/, 'MBC'], [/^TRN|transN/i, 'TRN'],
];
const STATIONS = [
  'Zürich HB|Bern|Basel SBB|Genève|Lausanne|Luzern|St. Gallen|Chur|Olten|Winterthur|Biel/Bienne|Fribourg/Freiburg',
  'Neuchâtel|Thun|Spiez|Brig|Visp|Interlaken Ost|Zug|Arth-Goldau|Bellinzona|Lugano|Schaffhausen|Aarau|Baden',
  'Rapperswil SG|Wädenswil|Pfäffikon SZ|Herisau|Wattwil|Weinfelden|Frauenfeld|Romanshorn|Kreuzlingen|Wil SG|Sargans',
  'Landquart|Davos Platz|St. Moritz|Disentis/Mustér|Thusis|Klosters Platz|Engelberg|Stans|Meiringen|Sarnen|Bulle',
  'Romont FR|Palézieux|La Chaux-de-Fonds|Le Locle|Morges|Bière|Oensingen|Balsthal|Zürich Selnau|Sihlwald|Burgdorf',
  'Langenthal|Solothurn|Zweisimmen|Montreux|Yverdon-les-Bains|Sion|Martigny|Delémont|Zürich Oerlikon',
  'Zürich Stadelhofen|Uster|Bülach|Lenzburg|Brugg AG|Langnau i.E.|Konolfingen|Murten/Morat|Payerne|Ilanz|Poschiavo',
  'Scuol-Tarasp|Samedan|Glarus|Ziegelbrücke|Einsiedeln|Arosa|Giswil|Lyss|Moutier|Porrentruy|Nyon|Vevey|Aigle',
  'Sierre/Siders|Locarno|Mendrisio|Liestal|Laufen|Frick|Wohlen AG|Rotkreuz|Sursee|Huttwil|Belp|Schwarzenburg|Buttes',
  'Châtel-St-Denis|Broc-Fabrique|Affoltern am Albis|Meilen|Dietikon|Wetzikon ZH|Rorschach|Altstätten SG',
  'Stein am Rhein|Neuhausen|Koblenz|Zofingen|Langnau am Albis-Gattikon|Le Day|Les Brenets|Les Ponts-de-Martel',
  'Apples|Pontresina|Tirano|Erstfeld|Flüelen|Brunnen|Schwyz|Wolhusen|Escholzmatt|Hasle-Rüegsau|Ramsei',
  'Sumiswald-Grünen|Kerzers|Ins|Estavayer-le-Lac|Avenches',
].join('|').split('|');

interface Train { evu: string; operator: string; number: string; category: string; trip: string; date: string; dep: number; from: string }
interface EndCompare { uic: string; tapi: number; engine: number; count: boolean; classes: boolean; sectors: boolean; tapiSig?: string; engineSig?: string }
interface Row { train: Train; tapi: string; engine: string; miss: boolean; ends?: EndCompare[] }

async function getJson(url: string): Promise<{ status: number; json: any }> {
  for (let attempt = 0; ; attempt++) {
    try {
      const r = await fetch(url, { headers: { 'User-Agent': AGENT }, signal: AbortSignal.timeout(20_000) });
      const json = await r.json().catch(() => null);
      if (r.status >= 500 && attempt < 2) {
        await sleep(3000);
        continue;
      }
      return { status: r.status, json };
    } catch {
      if (attempt >= 2) return { status: 0, json: null };
      await sleep(3000);
    }
  }
}

const fmt = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
});
const swiss = (ms: number) => {
  const p = Object.fromEntries(fmt.formatToParts(new Date(ms)).map((x) => [x.type, x.value]));
  return { day: `${p.year}-${p.month}-${p.day}`, minute: `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}` };
};
async function pool<T>(items: T[], n: number, fn: (x: T) => Promise<void>) {
  let i = 0;
  await Promise.all(Array.from({ length: n }, async () => { while (i < items.length) await fn(items[i++]); }));
}

const now = Date.now(), trains = new Map<string, Train>(), ops = new Map<string, number>();
await pool(STATIONS.flatMap((s) => [-60, 0, 60].map((m) => ({ s, at: now + m * 60e3 }))), 4, async ({ s, at }) => {
  const q = new URLSearchParams({ station: s, datetime: swiss(at).minute, limit: '100' });
  q.append('transportations[]', 'train');
  for (const j of (await getJson(TAPI + 'stationboard?' + q)).json?.stationboard || []) {
    const dep = Date.parse(j.stop?.departure || '');
    if (!(dep >= now - 90 * 60e3 && dep <= now + 120 * 60e3)) continue;
    ops.set(j.operator, (ops.get(j.operator) || 0) + 1);
    const evu = EVU.find(([re]) => re.test(String(j.operator || '')))?.[1], number = String(j.name || '').replace(/^0+/, '');
    if (!evu || !/^\d{1,6}$/.test(number) || !j.trip?.id) continue;
    const date = j.trip.date || swiss(dep).day, key = `${evu}/${date}/${number}`, had = trains.get(key);
    if (!SKIP.has(key) && (!had || dep < had.dep)) {
      trains.set(key, { evu, operator: j.operator, number, category: j.category || '', trip: j.trip.id, date, dep, from: s });
    }
  }
});
console.error(`operators seen: ${[...ops].sort((a, b) => b[1] - a[1]).map(([o, n]) => `${o} ${n}`).join(', ')}`);

const kante = kanteClient(ENGINE, AGENT);
let lastEngine = 0;
async function engineFormation(t: Train): Promise<{ formation: Formation } | { code: number; message: string }> {
  for (let attempt = 0; ; attempt++) {
    const wait = lastEngine + 60e3 / RATE - Date.now();
    if (wait > 0) await sleep(wait);
    lastEngine = Date.now();
    try {
      return { formation: await kante.getFormation({ evu: t.evu, date: t.date, train: t.number }) };
    } catch (e) {
      const code = (e as { code?: number }).code ?? -1, message = (e as { rawMessage?: string }).rawMessage || String(e);
      if ([4, 8, 14].includes(code) && attempt < 4) {
        await sleep(20_000);
        continue;
      }
      return { code, message };
    }
  }
}

const seats = (cs: TrainCoach[] | null) => (cs || []).filter((c) => !['loco', 'other', 'luggage'].includes(c.kind));
const sameEitherWay = (a: string[], b: string[]) => a.join(' ') === b.join(' ') || a.join(' ') === [...b].reverse().join(' ');
const sig = (cs: TrainCoach[]) => cs.map((c) => `${c.cls}${c.sectors.join('')}`).join(' ');
function compareEnd(f: Formation, stops: TripFormationStop[], uic: string, arriving: boolean): EndCompare {
  const a = seats(parseTripFormation(stops, uic)), b = seats(parseFormation(f, uic, null, arriving));
  const classes = sameEitherWay(a.map((c) => String(c.cls)), b.map((c) => String(c.cls)));
  const sectors = a.length === b.length && [b, [...b].reverse()].some((bb) =>
    a.every((c, i) => c.sectors.every((s) => bb[i].sectors.includes(s))),
  );
  return {
    uic, tapi: a.length, engine: b.length, count: a.length === b.length, classes, sectors,
    ...(a.length !== b.length || !classes ? { tapiSig: sig(a), engineSig: sig(b) } : {}),
  };
}

const byEvu = groupBy([...trains.values()].sort((a, b) => a.dep - b.dep), (t) => t.evu);
console.error(`${trains.size} trains: ${[...byEvu].map(([e, ts]) => `${e} ${ts.length}`).join(', ')}`);
const queues = [...byEvu.values()].map((ts) => [...ts]), sample: Train[] = [];
while (sample.length < WANT && queues.some((q) => q.length)) {
  for (const q of queues) if (q.length && sample.length < WANT) sample.push(q.shift()!);
}
sample.sort((a, b) => a.dep - b.dep);
console.error(`asking for ${sample.length} trains, ${RATE}/min (~${Math.ceil(sample.length / RATE)} min)`);

const rows: Row[] = [], started = Date.now();
await pool(sample, 3, async (t) => {
  const r = await getJson(TAPI + 'formation?' + new URLSearchParams({ id: t.trip, date: t.date }));
  const stops: TripFormationStop[] = Array.isArray(r.json?.stops) ? r.json.stops : [];
  const withC = stops.filter((s) => s.coaches?.length);
  const tapi = r.status !== 200 ? `http ${r.status}` : withC.length ? 'coaches' : String(r.json?.status || 'none');
  const e = await engineFormation(t);
  const engine = 'formation' in e
    ? (e.formation.vehicles.length ? 'coaches' : 'empty')
    : e.code === 5 ? 'none' : `error ${e.code} ${e.message}`;
  const row: Row = { train: t, tapi, engine, miss: tapi === 'coaches' && (engine === 'none' || engine === 'empty') };
  if (tapi === 'coaches' && 'formation' in e && e.formation.vehicles.length) {
    const first = withC[0], last = withC[withC.length - 1];
    row.ends = [
      compareEnd(e.formation, stops, String(first.station?.id), false),
      ...(last !== first ? [compareEnd(e.formation, stops, String(last.station?.id), true)] : []),
    ];
  }
  rows.push(row);
  if (row.miss) console.error(`  miss  ${t.evu} ${t.category} ${t.number} (${t.date}, ${t.trip})`);
  if (rows.length % 100 === 0) {
    console.error(`  ${rows.length}/${sample.length} in ${Math.round((Date.now() - started) / 60e3)} min, ${rows.filter((x) => x.miss).length} misses`);
    if (OUT) fs.writeFileSync(OUT, JSON.stringify(rows, null, 1));
  }
});
if (OUT) fs.writeFileSync(OUT, JSON.stringify(rows, null, 1));

const cnt = (rs: Row[], f: (r: Row) => boolean) => rs.filter(f).length;
const ends = rows.flatMap((r) => r.ends || []), pct = (n: number, d: number) => (d ? `${n}/${d} (${(100 * n / d).toFixed(1)} %)` : '0/0');
console.log(`engine: ${ENGINE}\ntrains: ${rows.length}`);
for (const [evu] of byEvu) {
  const rs = rows.filter((r) => r.train.evu === evu);
  if (!rs.length) continue;
  console.log(
    `  ${evu.padEnd(7)} ${String(rs.length).padStart(5)}  tapi ${cnt(rs, (r) => r.tapi === 'coaches')},`
      + ` engine ${cnt(rs, (r) => r.engine === 'coaches')}, both ${cnt(rs, (r) => r.tapi === 'coaches' && r.engine === 'coaches')},`
      + ` engine-only ${cnt(rs, (r) => r.tapi !== 'coaches' && r.engine === 'coaches')},`
      + ` misses ${cnt(rs, (r) => r.miss)}, errors ${cnt(rs, (r) => r.engine.startsWith('error'))}`,
  );
}
console.log(`misses: ${cnt(rows, (r) => r.miss)}; errors: ${cnt(rows, (r) => r.engine.startsWith('error'))}`);
console.log(
  `ends ${ends.length}: count ${pct(ends.filter((e) => e.count).length, ends.length)},`
    + ` classes ${pct(ends.filter((e) => e.classes).length, ends.length)},`
    + ` sectors ${pct(ends.filter((e) => e.sectors).length, ends.length)}`,
);
for (const r of rows.filter((x) => x.miss)) {
  console.log(`  miss ${r.train.evu} ${r.train.category} ${r.train.number} ${r.train.date} ${r.train.trip}`);
}
