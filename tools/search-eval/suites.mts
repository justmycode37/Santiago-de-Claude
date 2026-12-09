// The suites besides the search bar's (eval.mts --suite kinds | reverse), each against what the app shows today:
// - kinds: a kind of place around a town (cases-kinds.json). The reference is a category's list as the app makes it
//   now (src/places.ts: Photon's reverse search by OpenStreetMap tag, the circle widened when it finds few; then
//   src/app/categories.ts: the 30 nearest, their details from OpenStreetMap and Wikidata, ranked by how well known
//   and how near). The candidate is the engine's Search by tag (SearchRequest.tags, radius_m, near), asked the way
//   photonNearby() asks Photon.
// - reverse: a dropped pin's label (cases-reverse.json). The reference is PlaceSearch.reverse() (Photon's reverse:
//   a named place within 30 m first, "Near …" beyond 80 m); the candidate is the engine's Reverse with the same rule
//   applied to its answer and dist_m.
// eval.mts replays the answers and gives the engine's; see tools/search-eval/README.md.
import fs from 'node:fs';
import { create } from '@bufbuild/protobuf';
import { PlaceKind, coord, ll, type Place, type SearchRequest, type SearchResponse } from '../../src/kante-api.ts';
import { SearchRequestSchema, type Meta } from '../../src/gen/kante/v1/engine_pb.js';

/** A kind of place asked for around a town (make-suites.mts). */
export interface KindCase {
  /** 'kinds/K001' */
  id: string;
  /** How big the place is: city, town, village (Switzerland), or li (Liechtenstein). */
  group: string;
  /** The town or village, and its OpenStreetMap node. */
  place: string;
  src: string;
  /** Where the map is centred (the town's node). */
  at: LngLat;
  /** The category of src/places.ts (CATEGORIES), and what is typed for it (a word that names it). */
  label: string;
  query: string;
}
/** A pin dropped on the map (make-suites.mts). */
export interface PinCase {
  /** 'reverse/R001' */
  id: string;
  /** built (somewhere among Switzerland's houses), li (among Liechtenstein's) or poi (right on a named place). */
  group: string;
  at: LngLat;
  /** poi: the place it is on. */
  poi?: { name: string; tag: string; src: string };
}

interface Bounds { contains(ll: LngLat): boolean }
/** What the suites use of src/places.ts (imported by eval.mts with the page's globals stubbed; its types need the page's). */
export interface PlaceSearchResult { id: string; title: string; lngLat: LngLat; distance: number | null; score?: number; photo?: string; hours?: string; website?: string }
export interface PlacesModule {
  CATEGORIES: { label: string; words: string[]; tags: string[]; names?: RegExp }[];
  PlaceSearch: {
    search(text: string, o: { center: LngLat; origin: LngLat; radiusKm: number; google: boolean }): Promise<{ category: string | null; results: PlaceSearchResult[] }>;
    enrich(list: PlaceSearchResult[]): Promise<PlaceSearchResult[]>;
    reverse(ll: LngLat): Promise<{ title: string } | null>;
    matchCategory(text: string): string | null;
  };
}
export interface SuiteContext {
  here: URL;
  kante: string;
  /** cases asked at once */
  parallel: number;
  isLive: boolean;
  group?: string;
  shard: number[] | null;
  record: boolean;
  check: boolean;
  args: string[];
  opt(name: string): string | undefined;
  baselineFile: URL;
  /** src/places.ts, with the page's fetch replayed */
  places: PlacesModule;
  engineSearch(q: SearchRequest): Promise<SearchResponse | null>;
  engineReverse(pos: LngLat): Promise<Place | null>;
  engineMeta(): Promise<Meta | null>;
  /** Answers needed and not recorded, so far, and the first of them */
  missing(): number;
  lacking(): string[];
  /** Puts the map there (its middle, half its diagonal in km) */
  view(at: LngLat, km: number): void;
  bounds(): Bounds;
  distM(a: LngLat, b: LngLat): number;
  /** i cases of n are done */
  progress(i: number, n: number): void;
  /** Saves the answers (after a full --record, only those asked for) */
  done(): Promise<void>;
}

const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
const pct = (x: number | null) => (x == null || Number.isNaN(x) ? '    –' : (x * 100).toFixed(1).padStart(5));
const mean = (xs: (number | null)[]) => { const v = xs.filter((x): x is number => x != null && !Number.isNaN(x)); return v.length ? v.reduce((a, b) => a + b, 0) / v.length : null; };
const share = <T,>(xs: T[], f: (x: T) => boolean) => (xs.length ? xs.filter(f).length / xs.length : null);
/** Each case through `f`, `n` at a time (recording waits mostly on the servers' answers). */
async function each<T>(ctx: SuiteContext, list: T[], f: (x: T) => Promise<void>) {
  let next = 0, done = 0;
  const worker = async () => { while (next < list.length) { await f(list[next++]); ctx.progress(done++, list.length); } };
  await Promise.all(Array.from({ length: Math.min(ctx.parallel, list.length) }, worker));
}

export async function run(suite: 'kinds' | 'reverse', ctx: SuiteContext): Promise<number> {
  const file = new URL(`cases-${suite}.json`, ctx.here);
  const all: (KindCase | PinCase)[] = JSON.parse(fs.readFileSync(file, 'utf8'));
  const groups = ctx.group?.split(',');
  const cases = all.filter((c, i) => (!groups || groups.includes(c.group) || groups.includes((c as KindCase).label)) && (!ctx.shard || i % ctx.shard[1] === ctx.shard[0]));
  if (!cases.length) { console.error(`no cases${ctx.group ? ` in group ${ctx.group}` : ''}`); return 2; }
  const meta = await ctx.engineMeta();
  const features = meta ? meta.features : null;
  return suite === 'kinds' ? kinds(cases as KindCase[], ctx, features) : reverse(cases as PinCase[], ctx, features);
}

// ---------------------------------------------------------------- kinds

/** How good a place is, for ranking a category: src/app/categories.ts placeScore() (copied: that module needs the
 *  page), for OpenStreetMap's places (no Google rating). */
const placeScore = (score: number, km: number, inView: boolean) => score - km * 0.6 - (inView ? 0 : 3);
/** A place of either list, as the scores need it. */
interface Item { id: string; name: string; ll: LngLat; photo: boolean; hours: boolean; website: boolean }
interface KindScore {
  /** the reference's places (all it found, at most 40), and the ten it shows first */
  ref: number;
  refInfo: Info;
  /** the candidate's: null when the engine cannot be asked (no "search-tags") */
  cand: number | null;
  candInfo: Info | null;
  /** of the reference's places, the share in the candidate's 40; of the ten shown, the share in them */
  recall: number | null;
  recallShown: number | null;
  /** of the reference's five nearest, the share among the candidate's five nearest */
  near5: number | null;
  unnamed: number | null;
}
/** 'N123' from the app's 'osm:N123', or from an engine's 'poi:<code>' (code = OpenStreetMap id << 2 | 0 node, 1 way,
 *  2 relation: engines with "search-tags"; before, the code was an index of the engine's own). */
const osmId = (id: string) => {
  const m = /^osm:([NWR])(\d+)$/i.exec(id);
  if (m) return m[1].toUpperCase() + m[2];
  const p = /^poi:(\d+)$/.exec(id);
  return p ? 'NWR'[Number(BigInt(p[1]) & 3n)] + String(BigInt(p[1]) >> 2n) : null;
};
/** The same place: the same OpenStreetMap object when both say, else the same name (or one in the other) within 50 m. */
function same(a: Item, b: Item, distM: SuiteContext['distM']) {
  const ia = osmId(a.id), ib = osmId(b.id);
  if (ia && ib) return ia === ib;
  const na = fold(a.name), nb = fold(b.name);
  return !!na && !!nb && (na === nb || na.includes(nb) || nb.includes(na)) && distM(a.ll, b.ll) <= 50;
}
/** Of the first ten shown: how many have a photo, opening hours, a website; and how many there are. */
type Info = [photo: number, hours: number, website: number, n: number];
const infoOf = (xs: Item[]): Info => [xs.filter((x) => x.photo).length, xs.filter((x) => x.hours).length, xs.filter((x) => x.website).length, xs.length];

async function kinds(cases: KindCase[], ctx: SuiteContext, features: string[] | null): Promise<number> {
  const { places, distM } = ctx;
  const cats = new Map(places.CATEGORIES.map((c) => [c.label, c]));
  const canTags = !!features?.includes('search-tags');
  const scores: Record<string, KindScore> = {};
  await each(ctx, cases, async (c) => {
    const cat = cats.get(c.label);
    if (!cat) throw new Error(`${c.id}: no category ${c.label} in src/places.ts`);
    // the reference: the category's list as the app makes it (categories.ts loadCategory(): the map there, no GPS)
    // (Photon failing: the app lists nothing found online)
    const answer = await places.PlaceSearch.search(c.query, { center: c.at, origin: c.at, radiusKm: 1.5, google: false }).catch(() => ({ category: c.label, results: [] }));
    if (answer.category !== c.label) throw new Error(`${c.id}: "${c.query}" is ${answer.category}, not ${c.label}`);
    const found: PlaceSearchResult[] = answer.results.slice().sort((a, b) => (a.distance ?? 0) - (b.distance ?? 0)).slice(0, 30);
    await places.PlaceSearch.enrich(found).catch(() => found);
    ctx.view(c.at, 1.5);
    const view = ctx.bounds(); // (at once: other cases move the map while this one waits)
    const shown = found.map((p) => ({ p, s: placeScore(p.score || 0, distM(c.at, p.lngLat) / 1000, view.contains(p.lngLat))
      + (cat.label.startsWith('Town halls') && /migra|einwohner|integration|population/i.test(p.title) ? 4 : 0) }))
      .sort((a, b) => b.s - a.s).slice(0, 15).map((x) => x.p);
    const item = (p: PlaceSearchResult): Item => ({ id: p.id, name: p.title, ll: p.lngLat, photo: !!p.photo, hours: !!p.hours, website: !!p.website });
    const ref = answer.results.map(item), refShown = shown.slice(0, 10).map(item), refNear = found.slice(0, 5).map(item);
    let cand: Item[] | null = null, candShown: Item[] = [];
    if (canTags) {
      // as photonNearby() asks Photon: 1.5 km, then 6 km when that finds fewer than six; the names filter of town halls
      const ask = async (radiusM: number) => {
        const res = await ctx.engineSearch(create(SearchRequestSchema, { q: '', near: coord(c.at), tags: cat.tags, radiusM, limit: 40 }));
        return res && res.results.filter((p) => !cat.names || p.tag === 'amenity:townhall' || cat.names.test(p.name));
      };
      let res = await ask(1500);
      if (res && res.length < 6) res = await ask(6000);
      if (res) {
        const dist = (p: Place) => p.distM ?? distM(c.at, ll(p.pos));
        const sorted = res.slice().sort((a, b) => dist(a) - dist(b));
        cand = sorted.map((p) => ({ id: p.id, name: p.name, ll: ll(p.pos), photo: !!p.info?.image, hours: !!p.info?.openingHours, website: !!p.info?.website }));
        // the ten the app would show first: ranked as categories.ts ranks OpenStreetMap's, by prominence (0…100, as
        // enrich()'s score of about 0…10) where the engine gives it, else by the details it has
        const known = (p: Place) => p.prominence != null ? p.prominence / 10
          : (p.info?.wikidata ? 3 : 0) + (p.info?.image ? 2 : 0) + (p.info?.website ? 1.5 : 0) + (p.info?.openingHours ? 1 : 0) + (+(p.info?.stars || 0) || 0) * 0.4;
        candShown = sorted.map((p, k) => ({ x: cand![k], s: placeScore(known(p), dist(p) / 1000, view.contains(ll(p.pos))) }))
          .sort((a, b) => b.s - a.s).slice(0, 10).map((x) => x.x);
      }
    }
    const recallOf = (xs: Item[], pool: Item[]) => (xs.length ? xs.filter((x) => pool.some((y) => same(x, y, distM))).length / xs.length : null);
    scores[c.id] = {
      ref: ref.length, refInfo: infoOf(refShown),
      cand: cand ? cand.length : null, candInfo: cand ? infoOf(candShown) : null,
      recall: cand ? recallOf(ref, cand.slice(0, 40)) : null,
      recallShown: cand ? recallOf(shown.slice(0, 10).map(item), cand.slice(0, 40)) : null,
      near5: cand ? recallOf(refNear, cand.slice(0, 5)) : null,
      unnamed: cand ? cand.filter((x) => !x.name).length : null,
    };
  });
  await ctx.done();

  // ---- report ----
  const missing = ctx.missing();
  console.log(`\n${cases.length} pairs (kind × place)${missing ? `, ${missing} answers not recorded (run with --record)` : ''}, engine ${ctx.kante}`);
  if (!canTags) console.log(`The engine cannot search by kind of place (GetMeta features lack "search-tags"${features ? '' : ': no meta recorded'}): the candidate is not available there.`);
  // shares of all the places shown first (each pair's first ten)
  const info = (xs: KindScore[], k: 'refInfo' | 'candInfo') => {
    const v = xs.map((x) => x[k]).filter((x): x is Info => !!x);
    const n = v.reduce((a, x) => a + x[3], 0);
    return [0, 1, 2].map((j) => pct(n ? v.reduce((a, x) => a + x[j], 0) / n : null)).join(' ');
  };
  const line = (name: string, list: KindCase[]) => {
    const xs = list.map((c) => scores[c.id]);
    const ref = `${pct(share(xs, (x) => !x.ref))} ${(mean(xs.map((x) => x.ref)) ?? 0).toFixed(1).padStart(5)}  ${info(xs, 'refInfo')}`;
    const cand = canTags ? `${pct(mean(xs.map((x) => x.recall)))} ${pct(mean(xs.map((x) => x.recallShown)))} ${pct(mean(xs.map((x) => x.near5)))} ${pct(share(xs, (x) => !x.cand))} ${(mean(xs.map((x) => x.cand)) ?? 0).toFixed(1).padStart(5)}  ${info(xs, 'candInfo')}`
      : '   not available here';
    return `${name.slice(0, 22).padEnd(22)}${String(list.length).padStart(4)} │ ${ref} │ ${cand}`;
  };
  console.log(`\n${''.padEnd(26)} │ the app today (Photon)               │ the engine's Search by tag`);
  console.log(`${'group'.padEnd(22)}   n │ empty  mean  photo hours   web │ rec40 rec10 near5 empty  mean  photo hours   web`);
  console.log('─'.repeat(110));
  const byGroup = [...new Set(cases.map((c) => c.group))];
  for (const g of byGroup) console.log(line(g, cases.filter((c) => c.group === g)));
  console.log('─'.repeat(110));
  for (const l of [...new Set(cases.map((c) => c.label))].sort()) console.log(line(`  ${l}`, cases.filter((c) => c.label === l)));
  console.log('─'.repeat(110));
  console.log(line('all', cases));
  console.log(`\nempty: no place found; mean: places found (the app: at most 40, named only). photo, hours, web: share of the first ten shown`);
  console.log(`(ranked as categories.ts ranks) that have one. rec40: share of the app's places among the engine's 40 nearest; rec10: of`);
  console.log(`the ten the app shows first; near5: of the app's five nearest, among the engine's five nearest. Same place: the`);
  console.log(`same OpenStreetMap object, or the same name within 50 m.`);
  const unnamed = mean(cases.map((c) => scores[c.id].unnamed));
  if (canTags && unnamed != null) console.log(`The engine's lists also hold ${unnamed.toFixed(1)} places without a name per pair (the app's have none).`);
  return gate(ctx, 'kinds', cases.map((c) => c.id), scores, canTags ? 'recall' : null, missing, (s) => (s as KindScore).recall);
}

// ---------------------------------------------------------------- reverse

/** The app's label for an engine's Reverse: places.ts reverse()'s rule on its answer (the engine picks the named
 *  place within 30 m or else the house or street; "Near …" beyond 80 m). An engine without "reverse-poi" answers the
 *  point itself (kind COORD) named after what is nearest, without dist_m: how far that is is not known, so no "Near". */
function engineLabel(p: Place | null, at: LngLat, distM: SuiteContext['distM']) {
  if (!p || !p.name) return null;
  const far = p.distM ?? (p.kind === PlaceKind.COORD ? 0 : distM(at, ll(p.pos)));
  return far > 80 ? `Near ${p.name}` : p.name;
}
const core = (label: string) => fold(label.replace(/^Near /, ''));
const streetOf = (label: string) => core(label).replace(/\s+\d+\s*\p{L}?$/u, '');
interface PinScore { ref: string | null; cand: string | null; exact: boolean; same: boolean; refPoi: boolean | null; candPoi: boolean | null }

async function reverse(cases: PinCase[], ctx: SuiteContext, features: string[] | null): Promise<number> {
  const { places, distM } = ctx;
  const scores: Record<string, PinScore> = {};
  await each(ctx, cases, async (c) => {
    const ref = await places.PlaceSearch.reverse(c.at).catch(() => null); // (the app then shows no label)
    const cand = engineLabel(await ctx.engineReverse(c.at), c.at, distM);
    const r = ref ? ref.title : null;
    const names = (l: string | null) => (c.poi && l ? core(l) === fold(c.poi.name) : null);
    scores[c.id] = { ref: r, cand, exact: !!r && r === cand, same: !!r && !!cand && (core(r) === core(cand) || streetOf(r) === streetOf(cand)),
      refPoi: names(r), candPoi: names(cand) };
  });
  await ctx.done();
  const missing = ctx.missing();
  console.log(`\n${cases.length} pins${missing ? `, ${missing} answers not recorded (run with --record)` : ''}, engine ${ctx.kante}`);
  console.log(`The engine ${features?.includes('reverse-poi') ? 'has' : 'lacks'} "reverse-poi" (a named place under the pin first, dist_m)${features ? '' : ' (no meta recorded)'}.`);
  const line = (name: string, list: PinCase[]) => {
    const xs = list.map((c) => scores[c.id]);
    const poi = list.every((c) => c.poi) ? `${pct(share(xs, (x) => !!x.refPoi))} ${pct(share(xs, (x) => !!x.candPoi))}` : '    –     –';
    return `${name.padEnd(10)}${String(list.length).padStart(5)} │ ${pct(share(xs, (x) => x.exact))} ${pct(share(xs, (x) => x.same))} │ ${pct(share(xs, (x) => !x.ref))} ${pct(share(xs, (x) => !x.cand))} │ ${poi}`;
  };
  console.log(`\n${''.padEnd(15)} │ agreement   │ says nothing │ names the place`);
  console.log(`${'group'.padEnd(10)}${'n'.padStart(5)} │ exact  same │   app engine │   app engine`);
  console.log('─'.repeat(64));
  for (const g of [...new Set(cases.map((c) => c.group))]) console.log(line(g, cases.filter((c) => c.group === g)));
  console.log('─'.repeat(64));
  console.log(line('all', cases));
  console.log(`\nexact: the same label; same: the same place or street ("Near" and house numbers aside). app: places.ts reverse()`);
  console.log(`(Photon); engine: its Reverse with the same rule. names the place: pins right on a named place, labelled with its name.`);
  if (ctx.opt('--show')) {
    const n = Number(ctx.opt('--show'));
    const odd = cases.filter((c) => !scores[c.id].same).slice(0, n);
    console.log(`\n${odd.length} pins the two label differently:`);
    for (const c of odd) console.log(`  ${c.id.padEnd(14)} ${c.at.join(', ')}  app ${JSON.stringify(scores[c.id].ref)}  engine ${JSON.stringify(scores[c.id].cand)}${c.poi ? `  (on ${JSON.stringify(c.poi.name)})` : ''}`);
  }
  return gate(ctx, 'reverse', cases.map((c) => c.id), scores, 'same', missing, (s) => ((s as PinScore).same ? 1 : 0));
}

// ---------------------------------------------------------------- baseline and gate

interface SuiteBaseline { note: string; kante: string; metric: string | null; scores: Record<string, unknown> }
/** --update-baseline writes the scores of each case; --check fails when the baseline or an answer is missing, the
 *  engine cannot answer, or the mean of the metric fell below the baseline's for these cases. */
function gate(ctx: SuiteContext, suite: string, ids: string[], scores: Record<string, unknown>, metric: string | null, missing: number, of: (s: unknown) => number | null) {
  const name = decodeURIComponent(ctx.baselineFile.pathname.split('/').pop()!);
  const saved: SuiteBaseline | null = fs.existsSync(ctx.baselineFile) ? JSON.parse(fs.readFileSync(ctx.baselineFile, 'utf8')) : null;
  if (ctx.args.includes('--update-baseline')) {
    if (missing || ctx.shard) { console.error('\n--update-baseline needs the cases all recorded (no --shard)'); return 2; }
    const keep = ctx.group && saved ? saved.scores : {};
    const out: SuiteBaseline = { note: `Scores per case of eval.mts --suite ${suite}, written by --update-baseline.`, kante: ctx.kante, metric, scores: { ...keep, ...scores } };
    fs.writeFileSync(ctx.baselineFile, JSON.stringify(out) + '\n');
    console.log(`\n${name} written`);
  }
  if (!ctx.check) return 0;
  if (!saved) { console.error(`\nNo baseline for this suite (${name}): --update-baseline first`); return 1; }
  if (missing) { console.error(`\n${missing} answers needed are not recorded (--record), such as\n${ctx.lacking().map((k) => `  ${k.slice(0, 160)}`).join('\n')}`); return 1; }
  if (!metric) { console.error(`\nThe engine ${ctx.kante} cannot answer this suite`); return 1; }
  const lacking = ids.filter((id) => !(id in saved.scores));
  if (lacking.length) { console.error(`\n${name} has no score for ${lacking.length} of these cases`); return 1; }
  if (saved.metric !== metric) { console.log(`\n${name} has no ${metric} of an engine that could answer (made with ${saved.kante}): nothing to compare`); return 0; }
  const now = mean(ids.map((id) => of(scores[id]))), was = mean(ids.map((id) => of(saved.scores[id])));
  if (now != null && was != null && now < was - 1e-9) { console.error(`\n${metric} fell from ${pct(was)} % (${saved.kante}) to ${pct(now)} %`); return 1; }
  return 0;
}
