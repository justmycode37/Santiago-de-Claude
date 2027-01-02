// Diagnostic & parity checks CLI: formation-parity | check-ppocr.
// Usage: node tools/cli-checks.mts <formation-parity|check-ppocr> [options]
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';
import { loadRules, rulesNow } from '../apps/web/src/rules.ts';
import { openSight, sightText } from '../apps/web/src/sight.ts';
import { withRules } from '../apps/web/tests/test-util.mts';
import type { Formation } from '../apps/web/src/gen/kante/v1/engine_pb.js';
import { tileOf } from '../apps/web/src/geo.ts';
import type { Vehicle } from '../apps/web/src/kante-api.ts';
import { loadModels, readRegion, type OcrImage, type OcrRuntime } from '../apps/web/src/ppocr.ts';
import { fromSwiss } from '../apps/web/src/swiss-time.ts';
import { parseFormation, type TrainCoach } from '../apps/web/src/train-formation.ts';
import { parseTripFormation, type TripFormationStop } from './formation-reference.mts';
import { MODELS_CACHE, fetchModels } from '../apps/web/scripts/models.mts';
import { ENGINE_URL, ensure, groupBy, inc, kanteClient, opt, pool, runCmd, sleep } from './lib.mts';

await runCmd(
  {
    'formation-parity': formationParity,
    'check-ppocr': checkPpocr,
  },
  'Usage: node tools/cli-checks.mts <formation-parity|check-ppocr> [options]',
);
async function formationParity(args: string[]) {
  withRules();
  await loadRules();
  interface Train {
    evu: string;
    operator: string;
    number: string;
    category: string;
    trip: string;
    date: string;
    dep: number;
    from: string;
  }
  interface EndCompare {
    uic: string;
    tapi: number;
    engine: number;
    count: boolean;
    classes: boolean;
    sectors: boolean;
    tapiSig?: string;
    engineSig?: string;
  }
  interface Row {
    train: Train;
    tapi: string;
    engine: string;
    miss: boolean;
    ends?: EndCompare[];
  }
  const o = (k: string, d = '') => opt(k, d, args),
    ENGINE = o('--engine', ENGINE_URL);
  const WANT = +o('--trains', '2000'),
    RATE = +o('--rate', '24'),
    OUT = o('--out');
  const SKIP = new Set(
    o('--skip')
      .split(',')
      .filter(Boolean)
      .flatMap((f) =>
        (JSON.parse(fs.readFileSync(f, 'utf8')) as Row[]).map(
          (r) => `${r.train.evu}/${r.train.date}/${r.train.number}`,
        ),
      ),
  );
  const TAPI = 'https://transport.opendata.ch/v1/',
    AGENT = 'santiago-de-claude-tools/1.0 (formation parity)';
  const EVU: [RegExp, string][] = [
    [/^SBB$/, 'SBBP'],
    [/^BLS/, 'BLSP'],
    [/^THURBO$/i, 'THURBO'],
    [/^RhB$/, 'RhB'],
    [/^SOB/, 'SOB'],
    [/^ZB$/, 'ZB'],
    [/^SZU$/, 'SZU'],
    [/^TPF/, 'TPF'],
    [/^OeBB$/, 'OeBB'],
    [/^VDBB$/, 'VDBB'],
    [/^MBC/, 'MBC'],
    [/^TRN|transN/i, 'TRN'],
  ];
  const STATIONS = [
    'Zürich HB|Bern|Basel SBB|Genève|Lausanne|Luzern|St. Gallen|Chur|Olten|Winterthur|Biel/Bienne|Fribourg/Freiburg|Neuchâtel|Thun|Spiez|Brig|Visp|Interlaken Ost|Zug',
    'Arth-Goldau|Bellinzona|Lugano|Schaffhausen|Aarau|Baden|Rapperswil SG|Wädenswil|Pfäffikon SZ|Herisau|Wattwil|Weinfelden|Frauenfeld|Romanshorn|Kreuzlingen|Wil SG',
    'Sargans|Landquart|Davos Platz|St. Moritz|Disentis/Mustér|Thusis|Klosters Platz|Engelberg|Stans|Meiringen|Sarnen|Bulle|Romont FR|Palézieux|La Chaux-de-Fonds|Le Locle',
    'Morges|Bière|Oensingen|Balsthal|Zürich Selnau|Sihlwald|Burgdorf|Langenthal|Solothurn|Zweisimmen|Montreux|Yverdon-les-Bains|Sion|Martigny|Delémont|Zürich Oerlikon',
    'Zürich Stadelhofen|Uster|Bülach|Lenzburg|Brugg AG|Langnau i.E.|Konolfingen|Murten/Morat|Payerne|Ilanz|Poschiavo|Scuol-Tarasp|Samedan|Glarus|Ziegelbrücke|Einsiedeln',
    'Arosa|Giswil|Lyss|Moutier|Porrentruy|Nyon|Vevey|Aigle|Sierre/Siders|Locarno|Mendrisio|Liestal|Laufen|Frick|Wohlen AG|Rotkreuz|Sursee|Huttwil|Belp|Schwarzenburg',
    'Buttes|Châtel-St-Denis|Broc-Fabrique|Affoltern am Albis|Meilen|Dietikon|Wetzikon ZH|Rorschach|Altstätten SG|Stein am Rhein|Neuhausen|Koblenz|Zofingen',
    'Langnau am Albis-Gattikon|Le Day|Les Brenets|Les Ponts-de-Martel|Apples|Pontresina|Tirano|Erstfeld|Flüelen|Brunnen|Schwyz|Wolhusen|Escholzmatt|Hasle-Rüegsau',
    'Ramsei|Sumiswald-Grünen|Kerzers|Ins|Estavayer-le-Lac|Avenches',
  ]
    .join('|')
    .split('|');
  async function retry<T>(max: number, delay: number, fn: (last: boolean) => Promise<T | undefined>): Promise<T> {
    for (let i = 0; ; i++) {
      const res = await fn(i >= max);
      if (res !== undefined) return res;
      await sleep(delay);
    }
  }
  const getJson = (url: string) =>
    retry<{ status: number; json: any }>(2, 3000, async (last) => {
      try {
        const r = await fetch(url, { headers: { 'User-Agent': AGENT }, signal: AbortSignal.timeout(20_000) });
        return r.status < 500 || last ? { status: r.status, json: await r.json().catch(() => null) } : undefined;
      } catch {
        return last ? { status: 0, json: null } : undefined;
      }
    });
  const fmt = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Europe/Zurich',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
  });
  const swiss = (
    ms: number,
    p = Object.fromEntries(fmt.formatToParts(new Date(ms)).map((x) => [x.type, x.value])),
  ) => ({ day: `${p.year}-${p.month}-${p.day}`, minute: `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}` });
  const now = Date.now(),
    trains = new Map<string, Train>(),
    ops = new Map<string, number>();
  await pool(
    STATIONS.flatMap((s) => [-60, 0, 60].map((m) => ({ s, at: now + m * 60e3 }))),
    4,
    async ({ s, at }) => {
      const q = new URLSearchParams([
        ['station', s],
        ['datetime', swiss(at).minute],
        ['limit', '100'],
        ['transportations[]', 'train'],
      ]);
      for (const j of (await getJson(TAPI + 'stationboard?' + q)).json?.stationboard || []) {
        const dep = Date.parse(j.stop?.departure || '');
        if (!(dep >= now - 90 * 60e3 && dep <= now + 120 * 60e3)) continue;
        inc(ops, j.operator);
        const evu = EVU.find(([re]) => re.test(String(j.operator || '')))?.[1],
          number = String(j.name || '').replace(/^0+/, '');
        if (!evu || !/^\d{1,6}$/.test(number) || !j.trip?.id) continue;
        const date = j.trip.date || swiss(dep).day,
          key = `${evu}/${date}/${number}`,
          had = trains.get(key);
        if (!SKIP.has(key) && (!had || dep < had.dep))
          trains.set(key, {
            evu,
            operator: j.operator,
            number,
            category: j.category || '',
            trip: j.trip.id,
            date,
            dep,
            from: s,
          });
      }
    },
  );
  console.error(
    `operators seen: ${[...ops]
      .sort((a, b) => b[1] - a[1])
      .map(([o, n]) => `${o} ${n}`)
      .join(', ')}`,
  );
  const kante = kanteClient(ENGINE, AGENT);
  let lastEngine = 0;
  const engineFormation = (t: Train) =>
    retry<{ formation: Formation } | { code: number; message: string }>(4, 20_000, async (last) => {
      const wait = lastEngine + 60e3 / RATE - Date.now();
      if (wait > 0) await sleep(wait);
      lastEngine = Date.now();
      try {
        return { formation: await kante.getFormation({ evu: t.evu, date: t.date, train: t.number }) };
      } catch (e) {
        const code = (e as { code?: number }).code ?? -1,
          message = (e as { rawMessage?: string }).rawMessage || String(e);
        return ![4, 8, 14].includes(code) || last ? { code, message } : undefined;
      }
    });
  const seats = (cs: TrainCoach[] | null) => (cs || []).filter((c) => !['loco', 'other', 'luggage'].includes(c.kind));
  const sig = (cs: TrainCoach[]) => cs.map((c) => `${c.cls}${c.sectors.join('')}`).join(' ');
  const compareEnd = (f: Formation, stops: TripFormationStop[], uic: string, arriving: boolean): EndCompare => {
    const a = seats(parseTripFormation(stops, uic)),
      b = seats(parseFormation(f, uic, null, arriving)),
      revs = [b, [...b].reverse()];
    const classes = revs.some((bb) => a.map((c) => c.cls).join(' ') === bb.map((c) => c.cls).join(' '));
    const sectors =
      a.length === b.length && revs.some((bb) => a.every((c, i) => c.sectors.every((s) => bb[i].sectors.includes(s))));
    return {
      uic,
      tapi: a.length,
      engine: b.length,
      count: a.length === b.length,
      classes,
      sectors,
      ...((a.length !== b.length || !classes) && { tapiSig: sig(a), engineSig: sig(b) }),
    };
  };
  const byEvu = groupBy(
    [...trains.values()].sort((a, b) => a.dep - b.dep),
    (t) => t.evu,
  );
  console.error(`${trains.size} trains: ${[...byEvu].map(([e, ts]) => `${e} ${ts.length}`).join(', ')}`);
  const queues = [...byEvu.values()].map((ts) => [...ts]),
    sample: Train[] = [];
  while (sample.length < WANT && queues.some((q) => q.length))
    for (const q of queues) if (q.length && sample.length < WANT) sample.push(q.shift()!);
  sample.sort((a, b) => a.dep - b.dep);
  console.error(`asking for ${sample.length} trains, ${RATE}/min (~${Math.ceil(sample.length / RATE)} min)`);
  const rows: Row[] = [],
    started = Date.now();
  await pool(sample, 3, async (t) => {
    const r = await getJson(TAPI + 'formation?' + new URLSearchParams({ id: t.trip, date: t.date }));
    const stops: TripFormationStop[] = Array.isArray(r.json?.stops) ? r.json.stops : [],
      withC = stops.filter((s) => s.coaches?.length);
    const tapi = r.status !== 200 ? `http ${r.status}` : withC.length ? 'coaches' : String(r.json?.status || 'none'),
      e = await engineFormation(t);
    const engine =
      'formation' in e
        ? e.formation.vehicles.length
          ? 'coaches'
          : 'empty'
        : e.code === 5
          ? 'none'
          : `error ${e.code} ${e.message}`;
    const row: Row = { train: t, tapi, engine, miss: tapi === 'coaches' && (engine === 'none' || engine === 'empty') };
    if (tapi === 'coaches' && 'formation' in e && e.formation.vehicles.length) {
      const first = withC[0],
        last = withC.at(-1)!,
        cmp = (s: TripFormationStop, arr: boolean) => compareEnd(e.formation, stops, String(s.station?.id), arr);
      row.ends = last !== first ? [cmp(first, false), cmp(last, true)] : [cmp(first, false)];
    }
    rows.push(row);
    if (row.miss) console.error(`  miss  ${t.evu} ${t.category} ${t.number} (${t.date}, ${t.trip})`);
    if (rows.length % 100 === 0) {
      console.error(
        `  ${rows.length}/${sample.length} in ${Math.round((Date.now() - started) / 60e3)} min, ${rows.filter((x) => x.miss).length} misses`,
      );
      if (OUT) fs.writeFileSync(OUT, JSON.stringify(rows, null, 1));
    }
  });
  if (OUT) fs.writeFileSync(OUT, JSON.stringify(rows, null, 1));
  const cnt = (rs: Row[], f: (r: Row) => boolean) => rs.filter(f).length;
  const ends = rows.flatMap((r) => r.ends || []),
    pct = (n: number, d: number) => (d ? `${n}/${d} (${((100 * n) / d).toFixed(1)} %)` : '0/0');
  console.log(`engine: ${ENGINE}\ntrains: ${rows.length}`);
  for (const [evu] of byEvu) {
    const rs = rows.filter((r) => r.train.evu === evu);
    if (!rs.length) continue;
    console.log(
      `  ${evu.padEnd(7)} ${String(rs.length).padStart(5)}  tapi ${cnt(rs, (r) => r.tapi === 'coaches')}, engine ${cnt(rs, (r) => r.engine === 'coaches')}, ` +
        `both ${cnt(rs, (r) => r.tapi === 'coaches' && r.engine === 'coaches')}, engine-only ${cnt(rs, (r) => r.tapi !== 'coaches' && r.engine === 'coaches')}, ` +
        `misses ${cnt(rs, (r) => r.miss)}, errors ${cnt(rs, (r) => r.engine.startsWith('error'))}`,
    );
  }
  console.log(`misses: ${cnt(rows, (r) => r.miss)}; errors: ${cnt(rows, (r) => r.engine.startsWith('error'))}`);
  console.log(
    `ends ${ends.length}: count ${pct(ends.filter((e) => e.count).length, ends.length)}, ` +
      `classes ${pct(ends.filter((e) => e.classes).length, ends.length)}, sectors ${pct(ends.filter((e) => e.sectors).length, ends.length)}`,
  );
  for (const r of rows.filter((x) => x.miss))
    console.log(`  miss ${r.train.evu} ${r.train.category} ${r.train.number} ${r.train.date} ${r.train.trip}`);
}
async function checkPpocr(args: string[]) {
  const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
  const readPng = (file: string): OcrImage => {
    const b = fs.readFileSync(file),
      idat: Buffer[] = [];
    let width = 0,
      height = 0,
      type = 0;
    for (let p = 8; p < b.length; ) {
      const len = b.readUInt32BE(p),
        kind = b.toString('latin1', p + 4, p + 8),
        chunk = b.subarray(p + 8, p + 8 + len);
      if (kind === 'IHDR') {
        [width, height, type] = [chunk.readUInt32BE(0), chunk.readUInt32BE(4), chunk[9]];
        if (chunk[8] !== 8 || chunk[12]) throw new Error('unsupported PNG');
      } else if (kind === 'IDAT') idat.push(chunk);
      p += 12 + len;
    }
    const bpp = type === 6 ? 4 : type === 2 ? 3 : 0;
    if (!bpp) throw new Error(`unsupported PNG colour type ${type}`);
    const raw = zlib.inflateSync(Buffer.concat(idat)),
      stride = width * bpp,
      px = new Uint8Array(height * stride),
      data = new Uint8Array(width * height * 4);
    for (let y = 0; y < height; y++) {
      const f = raw[y * (stride + 1)],
        row = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
      for (let x = 0; x < stride; x++) {
        const a = x >= bpp ? px[y * stride + x - bpp] : 0,
          up = y ? px[(y - 1) * stride + x] : 0,
          ul = y && x >= bpp ? px[(y - 1) * stride + x - bpp] : 0;
        const pa = Math.abs(up - ul),
          pb = Math.abs(a - ul),
          pc = Math.abs(a + up - 2 * ul);
        px[y * stride + x] =
          (row[x] + [0, a, up, (a + up) >> 1, pa <= pb && pa <= pc ? a : pb <= pc ? up : ul][f]) & 255;
      }
    }
    for (let i = 0; i < width * height; i++)
      for (let k = 0; k < 4; k++) data[i * 4 + k] = k < bpp ? px[i * bpp + k] : 255;
    return { data, width, height };
  };
  const ort = (await import('onnxruntime-web' as string)) as OcrRuntime & { env: { wasm: { numThreads: number } } },
    dir = opt('--models', '', args);
  ort.env.wasm.numThreads = 1;
  if (!dir) await fetchModels();
  const tLoad = Date.now(),
    models = await loadModels(ort, async (u) => {
      const b = fs.readFileSync(
        dir
          ? path.join(dir, u.includes('_det_') ? 'det.onnx' : 'rec.onnx')
          : path.join(MODELS_CACHE, u.slice('models/hf/'.length)),
      );
      return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength) as ArrayBuffer;
    });
  console.log(`models ready in ${Date.now() - tLoad} ms`);
  const board = [
    ['10', 'Ostermundigen, Rüti'],
    ['10', 'Köniz, Schliern'],
    ['9', 'Wabern, Tram-Endstation'],
  ].map(([line, destination]) => ({ line, destination }));
  withRules();
  const sight = openSight(await loadRules());
  sight.departures(board, 0);
  let failed = 0;
  for (const name of ['near', 'far']) {
    const img = readPng(path.join(ROOT, 'shared', 'fixtures', `ppocr-display-${name}.png`)),
      t0 = Date.now(),
      words = await readRegion(models, img),
      { shows } = sight.compare(sight.display(words.map(sightText), [0, 0, 1, 1], 1, [])),
      ok = shows === 'wanted';
    if (!ok) failed++;
    const found = words.map((w) => `"${w.text}" ${w.score.toFixed(2)}`).join(', ');
    console.log(
      `${ok ? 'ok  ' : 'FAIL'}  ${name} ${img.width}×${img.height}, ${Date.now() - t0} ms: ${found} → ${shows}`,
    );
  }
  process.exit(failed ? 1 : 0);
}
