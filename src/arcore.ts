// DOM-free AR display matcher and temporal vehicle decision engine (boxes are [x, y, w, h] normalised 0–1).
export type ArBox = [number, number, number, number];
export interface ArText { text: string; box: ArBox; score: number }
export interface ArDetection { box: ArBox; score: number }
export interface ArCandidate { line: string; destination: string; vias?: string[]; isExpected?: boolean; rank?: number; group?: ArCandidate[] }
export interface ArReading {
  frameId: string;
  at: number;
  line: string | null;
  destination: string | null;
  outOfService: boolean;
  ambiguous: boolean;
  raw: string[];
  observed: ArText[];
  frameQuality: number;
}
export interface ArExpectation { line: string; destination: string; vias?: string[]; board?: ArCandidate[]; stopsBefore?: string[] }
export type ArDecisionState = 'unknown' | 'wrong' | 'match';
export type ArBasis = 'consensus' | 'best_single_frame';
export interface ArDecision {
  state: ArDecisionState;
  reason: string;
  other?: ArCandidate;
  observed?: string;
  basis?: ArBasis | null;
  confidence?: number | null;
  frames?: number;
}
type ArLineEvidence = 'exact' | 'confusable' | 'unseen' | 'contradicted';
type ArMatchOutcome = 'matched' | 'ambiguous' | 'unlisted' | 'unreadable';
interface ArCandidateScore {
  candidate: ArCandidate;
  destination: number;
  line: ArLineEvidence;
  observed: string;
  ocrScore: number;
  position: number;
  total: number;
}

const midX = (b: ArBox) => b[0] + b[2] / 2;
const midY = (b: ArBox) => b[1] + b[3] / 2;
const isEmptyBox = (b: ArBox) => !(b[2] > 0 && b[3] > 0);
const containsPoint = (b: ArBox, x: number, y: number) =>
  x >= b[0] && x < b[0] + b[2] && y >= b[1] && y < b[1] + b[3];
const containsBox = (o: ArBox, i: ArBox) =>
  !isEmptyBox(i) && i[0] >= o[0] && i[1] >= o[1] && i[0] + i[2] <= o[0] + o[2] && i[1] + i[3] <= o[1] + o[3];
const union = (a: ArBox, b: ArBox): ArBox => [
  Math.min(a[0], b[0]),
  Math.min(a[1], b[1]),
  Math.max(a[0] + a[2], b[0] + b[2]) - Math.min(a[0], b[0]),
  Math.max(a[1] + a[3], b[1] + b[3]) - Math.min(a[1], b[1]),
];
function iou(a: ArBox, b: ArBox) {
  const x0 = Math.max(a[0], b[0]), y0 = Math.max(a[1], b[1]), x1 = Math.min(a[0] + a[2], b[0] + b[2]), y1 = Math.min(a[1] + a[3], b[1] + b[3]);
  const area = x1 > x0 && y1 > y0 ? (x1 - x0) * (y1 - y0) : 0;
  return area ? area / Math.max(1e-6, a[2] * a[3] + b[2] * b[3] - area) : 0;
}
const OPTIONS = { containsBox, notYours: true };
const ABBREVIATIONS: Record<string, string> = {
  bhf: 'bahnhof', bf: 'bahnhof', bahnhf: 'bahnhof', hbf: 'hauptbahnhof',
  hb: 'hauptbahnhof', str: 'strasse', pl: 'platz', stn: 'station',
};
const CONFUSION: Record<string, string> = { o: '0', i: '1', l: '1', s: '5', b: '8', z: '2', g: '6' };
const GENERIC_STOP = new Set('endstation busendstation tramendstation bahnhof post dorf zentrum schleife station gare stazione'.split(' '));
const DROPPED_TERMINUS = new Set('endstation busendstation tramendstation schleife post dorf'.split(' '));
const IGNORED = new Set('bernmobil hybrid postauto sbb bls vbz bvb tpg tl rbs linie line ligne'.split(' '));
const VIA = new Set('via uber ia vla vio va ria wia'.split(' '));
const fold = (s: string) => String(s).replace(/ß/g, 'ss').normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
const wordCache = new Map<string, string[]>();
const variantCache = new Map<string, { words: string[]; weight: number }[]>();
const matchCache = new Map<string, ReturnType<typeof match>>();
function memo<V>(cache: Map<string, V>, max: number, key: string, compute: () => V, evictOldest = false): V {
  const hit = cache.get(key);
  if (hit !== undefined) return hit;
  const val = compute();
  if (cache.size > max) evictOldest ? cache.delete(cache.keys().next().value!) : cache.clear();
  cache.set(key, val);
  return val;
}
const words = (value: string) => memo(wordCache, 4096, value, () => fold(value).split(/[^a-z0-9]+/).filter(Boolean)
  .flatMap((w) => {
    const m = /^(\d{1,3})([a-z]{3,})$/.exec(w);
    return m ? [m[1], m[2]] : [w];
  })
  .flatMap((w) => (w.length > 4 && w.endsWith('bhf') ? [w.slice(0, -3), 'bahnhof'] : [ABBREVIATIONS[w] || w])));
const canonical = (v: string) => words(v).join(' ');
const isRouteToken = (w: string) => /^[a-z]{0,2}\d{1,3}[a-z]?$/.test(w);
const lineKey = (line: string) => words(line).join('').replace(/^(?:bus|tram|nfb|nft|b|t)(?=\d{1,3}[a-z]?$)/, '');
const confusionKey = (t: string) => t.replace(/[oilsbzg]/g, (c) => CONFUSION[c]);
const weightedVariants = (destination: string) => memo(variantCache, 512, destination, () => {
  const out: { words: string[]; weight: number }[] = [];
  const add = (w: string[], weight: number) => {
    if (w.length && !out.some((v) => v.words.join(' ') === w.join(' '))) out.push({ words: w, weight });
  };
  add(words(destination), 1);
  const at = destination.indexOf(',');
  if (at >= 0) {
    const locality = words(destination.slice(0, at));
    const stop = words(destination.slice(at + 1));
    const hasAll = (s: Set<string>) => s.has(stop.join('')) || stop.every((w) => s.has(w));
    if (locality.length >= 2) add([...locality.slice(1), ...stop], 1);
    if (hasAll(GENERIC_STOP)) {
      if (hasAll(DROPPED_TERMINUS)) add(locality, 0.92);
      add(stop, 0.75);
    } else add(stop, 1);
  }
  return out;
});
const COST = new Float64Array(16384).fill(1);
for (let i = 0; i < 128; i++) COST[i * 128 + i] = 0;
for (const [pairs, v] of [['ao ce ft bh hn il uv vw uw mw mn eo co', 0.5], ['o0 i1 l1 il s5 b8 z2 g6', 0]] as const)
  for (const p of pairs.split(' ')) COST[p.charCodeAt(0) * 128 + p.charCodeAt(1)] = COST[p.charCodeAt(1) * 128 + p.charCodeAt(0)] = v;
function toBytes(s: string) {
  const b = new Array<number>(s.length);
  for (let i = 0; i < s.length; i++) b[i] = s.charCodeAt(i) & 127;
  return b;
}
let prevRow = new Float64Array(64), curRow = new Float64Array(64);
function similarityBytes(x: number[], y: number[]) {
  if (!x.length || !y.length) return x.length === y.length ? 1 : 0;
  if (prevRow.length <= y.length) [prevRow, curRow] = [new Float64Array(y.length + 1), new Float64Array(y.length + 1)];
  let prev = prevRow, cur = curRow;
  for (let j = 0; j <= y.length; j++) prev[j] = j;
  for (let i = 1; i <= x.length; i++) {
    cur[0] = i;
    for (let j = 1, row = x[i - 1] * 128; j <= y.length; j++) cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + COST[row + y[j - 1]]);
    [prev, cur] = [cur, prev];
  }
  [prevRow, curRow] = [prev, cur];
  return 1 - prev[y.length] / Math.max(x.length, y.length);
}
const similarity = (a: string, b: string) => similarityBytes(toBytes(words(a).join('')), toBytes(words(b).join('')));
const destinationSimilarity = (a: string, b: string) =>
  Math.max(0, ...weightedVariants(a).flatMap((x) => weightedVariants(b).map((y) => similarity(x.words.join(''), y.words.join('')))));
const hasLetter = (s: string) => /\p{L}/u.test(s);
interface OcrRow {
  routeTokens: string[];
  destinationWords: string[];
  weight: number;
  score: number;
  isVia: boolean;
  letterCount: number;
}
function makeRows(texts: ArText[]): OcrRow[] {
  const usable = texts.filter((t) => Number.isFinite(t.score) && t.score >= 0.3 && !isEmptyBox(t.box))
    .sort((a, b) => midY(a.box) - midY(b.box));
  const tallest = Math.max(0, ...usable.filter((t) => hasLetter(t.text)).map((t) => t.box[3]));
  const groups: ArText[][] = [];
  for (const t of usable) {
    const g = groups.find(([r]) => {
      const ratio = t.box[3] / Math.max(r.box[3], 1e-6);
      return Math.abs(midY(r.box) - midY(t.box)) <= Math.max(r.box[3], t.box[3]) * 0.35 && ratio >= 0.45 && ratio <= 2.2;
    });
    if (g) g.push(t);
    else groups.push([t]);
  }
  const rows: OcrRow[] = [], seen = new Set<string>();
  const add = (value: string, height: number, score: number) => {
    const ws = words(value).filter((w) => !IGNORED.has(w)), key = ws.join(' ');
    if (!ws.length || seen.has(key)) return;
    seen.add(key);
    const dest = ws.filter((w) => !isRouteToken(w));
    rows.push({
      routeTokens: ws.filter((w) => isRouteToken(w) && !w.replace(/^[a-z]+/, '').startsWith('0')).map(lineKey),
      destinationWords: dest,
      weight: tallest > 0 && height < tallest * 0.75 ? 0.8 : 1,
      score,
      isVia: ws.length > 1 && VIA.has(ws[0]),
      letterCount: dest.join('').replace(/[^a-z]/g, '').length,
    });
  };
  for (const g of groups) {
    if (g.length > 1) {
      const joined = g.slice().sort((a, b) => a.box[0] - b.box[0]).map((t) => t.text).join(' ');
      add(joined, Math.max(...g.map((t) => t.box[3])), Math.min(...g.map((t) => t.score)));
    }
    for (const t of g) add(t.text, t.box[3], t.score);
  }
  return rows;
}
const DESTINATION_ACCEPT = 0.8, DESTINATION_ACCEPT_WITH_LINE = 0.7, MARGIN_ACCEPT = 0.25;
const UNLISTED_BELOW = 0.5, NOT_YOURS_MAX = 3, POSITION_WEIGHT = 0.3;
const LINE_TERM: Record<ArLineEvidence, number> = { exact: 0.6, confusable: 0.45, unseen: 0, contradicted: -0.6 };
const LINE_CONF: Record<ArLineEvidence, number> = { exact: 1, confusable: 0.85, unseen: 0.7, contradicted: 0.3 };
const identity = (c: ArCandidate): string =>
  c.group ? 'group:' + c.group.map(identity).sort().join('+') : lineKey(c.line) + '|' + canonical(c.destination);
const isAccepted = (s: ArCandidateScore) =>
  s.destination >= DESTINATION_ACCEPT || (s.destination >= DESTINATION_ACCEPT_WITH_LINE && (s.line === 'exact' || s.line === 'confusable'));
const baseConf = (s: ArCandidateScore) =>
  Math.min(1, s.destination) * LINE_CONF[s.line] * (0.6 + 0.4 * Math.min(1, Math.max(0, s.ocrScore)));
const sameDestination = (a: string, b: string, threshold = 0.9) =>
  weightedVariants(a).filter((v) => v.weight >= 1).some((u) =>
    weightedVariants(b).filter((v) => v.weight >= 1).some((v) => similarity(u.words.join(''), v.words.join('')) >= threshold));
const sameDisplay = (a: ArCandidate, b: ArCandidate) => lineKey(a.line) === lineKey(b.line) && sameDestination(a.destination, b.destination);
function windows(rows: OcrRow[]) {
  const out: { bytes: number[]; text: string; weight: number; score: number }[] = [], idx = new Map<string, number>();
  for (const row of rows) {
    const ws = row.isVia ? row.destinationWords.slice(1) : row.destinationWords;
    const weight = (row.isVia ? 0.7 : 1) * row.weight;
    for (let s = 0; s < ws.length; s++) for (let e = s, str = ''; e < Math.min(ws.length, s + 6) && (str += ws[e]).length <= 48; e++) {
      const w = { bytes: toBytes(str), text: ws.slice(s, e + 1).join(' '), weight, score: row.score };
      const at = idx.get(str);
      if (at == null) {
        idx.set(str, out.length);
        out.push(w);
      } else if (out[at].weight < weight || (out[at].weight === weight && out[at].score < row.score)) out[at] = w;
    }
  }
  return out;
}
function score(c: ArCandidate, wins: ReturnType<typeof windows>, routeTokens: string[]): ArCandidateScore {
  const viaVs = (c.vias || []).slice(0, 4).flatMap(weightedVariants).map((v) => ({ words: v.words, weight: v.weight * 0.9 }));
  const vs = [...weightedVariants(c.destination), ...viaVs];
  let best = 0, observed = '', ocrScore = 1;
  for (const v of vs) {
    const target = toBytes(v.words.join(''));
    for (const w of target.length ? wins : []) {
      const weight = v.weight * w.weight, a = w.bytes.length, b = target.length;
      if (a <= b * 2 + 4 && (Math.min(a, b) / Math.max(a, b)) * weight > best) {
        const sim = similarityBytes(target, w.bytes) * weight;
        if (sim > best) [best, observed, ocrScore] = [sim, w.text, w.score];
      }
    }
  }
  const key = lineKey(c.line);
  const line: ArLineEvidence = !routeTokens.length ? 'unseen' : routeTokens.includes(key) ? 'exact'
    : routeTokens.some((t) => confusionKey(t) === confusionKey(key)) ? 'confusable'
    : routeTokens.some((t) => t.length < key.length && (key.endsWith(t) || key.startsWith(t))) ? 'unseen' : 'contradicted';
  return { candidate: c, destination: best, line, observed, ocrScore, position: 0, total: 0 };
}
function notYours(scores: ArCandidateScore[], best: ArCandidateScore) {
  const own = OPTIONS.notYours ? scores.find((x) => x.candidate.isExpected) : null;
  if (!own || best.candidate.isExpected || sameDisplay(best.candidate, own.candidate)) return null;
  if (best.line === 'contradicted' || !isAccepted(best)) return null;
  if (own.destination >= UNLISTED_BELOW || own.line === 'exact' || own.line === 'confusable') return null;
  if (best.total - own.total < MARGIN_ACCEPT) return null;
  const close = scores.filter((x) => best.total - x.total < MARGIN_ACCEPT);
  if (close.some((x) => x.candidate.isExpected || sameDisplay(x.candidate, own.candidate))) return null;
  const kinds = close.filter((x, i) => close.findIndex((y) => sameDisplay(x.candidate, y.candidate)) === i).map((x) => x.candidate);
  if (kinds.length > NOT_YOURS_MAX) return null;
  if (kinds.length === 1) return { candidate: kinds[0], confidence: baseConf(best) };
  const sorted = kinds.slice().sort(
    (a, b) => (b.rank ?? 0) - (a.rank ?? 0) || lineKey(a.line).localeCompare(lineKey(b.line), undefined, { numeric: true }),
  );
  const same = sorted.every((c) => sameDestination(c.destination, sorted[0].destination));
  const candidate: ArCandidate = {
    line: [...new Set(sorted.map((c) => c.line))].join('/'),
    destination: same ? sorted[0].destination : '',
    group: sorted,
  };
  return { candidate, confidence: baseConf(best) };
}
interface ArMatchResult {
  outcome: ArMatchOutcome;
  best: ArCandidateScore | null;
  runnerUp: ArCandidateScore | null;
  margin: number;
  confidence: number;
  notYours: { candidate: ArCandidate; confidence: number } | null;
}
function match(texts: ArText[], candidates: ArCandidate[], positions?: Record<string, number>): ArMatchResult {
  const none: ArMatchResult = { outcome: 'unreadable', best: null, runnerUp: null, margin: 0, confidence: 0, notYours: null };
  const rows = makeRows(texts), routeTokens = rows.flatMap((r) => r.routeTokens);
  if (!candidates.length || !(rows.some((r) => r.letterCount >= 3) || routeTokens.length)) return none;
  const byId = new Map<string, ArCandidate>();
  for (const c of candidates) if (c.line && c.destination) {
    const k = identity(c), old = byId.get(k);
    if (!old || (c.isExpected && !old.isExpected)) {
      byId.set(k, old && !c.isExpected === !old.isExpected ? c : { ...c, rank: Math.max(c.rank ?? 0, old?.rank ?? 0) });
    } else if ((c.rank ?? 0) > (old.rank ?? 0)) byId.set(k, { ...old, rank: c.rank });
  }
  const wins = windows(rows), scores = [...byId.entries()].map(([k, c]) => {
    const s = score(c, wins, routeTokens), pos = positions?.[k] || 0;
    return { ...s, position: pos, total: s.destination + LINE_TERM[s.line] + pos * POSITION_WEIGHT };
  }).sort((a, b) => b.total - a.total);
  const best = scores[0];
  if (!best) return none;
  const runnerUp = scores.slice(1).find((s) => !sameDisplay(s.candidate, best.candidate)) || null;
  const margin = best.total - (runnerUp ? runnerUp.total : 0);
  const readable = rows.some((r) => r.letterCount >= 4);
  const outcome: ArMatchOutcome = isAccepted(best) && best.line !== 'contradicted'
    ? (margin >= MARGIN_ACCEPT ? 'matched' : 'ambiguous')
    : readable && best.destination < UNLISTED_BELOW ? 'unlisted' : readable ? 'ambiguous' : 'unreadable';
  const confidence = outcome === 'unreadable' ? 0 : baseConf(best) * (0.5 + 0.5 * Math.min(1, Math.max(0, margin) / 0.5));
  return { outcome, best, runnerUp, margin, confidence, notYours: outcome === 'ambiguous' ? notYours(scores, best) : null };
}
const normalize = (v: string) => fold(v).split(/[^\p{L}\p{M}\p{N}]+/u).filter(Boolean).join(' ');
const ROUTE = /^[A-Za-z]{0,2}\s?\d{1,3}$/;
const PAIR = /^\s*([A-Za-z]{0,2}\s?\d{1,3}|[A-Za-z])\s+(.+?)\s*$/;
const SUFFIX = /^\s*(.+?)\s+([A-Za-z]{0,2}\s?\d{1,3})\s*$/;
const CLOSED = [
  'ausser betrieb', 'außer betrieb', 'nicht einsteigen', 'dienstfahrt', 'extrafahrt',
  'out of service', 'not in service', 'depot', 'garage',
].map(normalize);
const inDisplayBand = (t: ArText, d: ArDetection) => midY(t.box) < d.box[1] + d.box[3] * 0.65;
const overlaps = (a: ArBox, b: ArBox) => a[0] < b[0] + b[2] && b[0] < a[0] + a[2] && a[1] < b[1] + b[3] && b[1] < a[1] + a[3];
const associated = (t: ArText, d: ArDetection, others: ArBox[]) =>
  !isEmptyBox(t.box) && OPTIONS.containsBox(d.box, t.box) && !others.some((o) => overlaps(o, t.box));
function adjacentDestination(text: ArText, route: ArText, eitherSide: boolean) {
  const h = Math.max(text.box[3], route.box[3]), r = text.box[3] / route.box[3];
  if (!(h > 0) || !(route.box[3] > 0) || r < 0.5 || r > 1.8 || !hasLetter(text.text)) return false;
  if (Math.abs(midY(text.box) - midY(route.box)) > h * 0.3) return false;
  return (text.box[0] >= route.box[0] + route.box[2] && text.box[0] - (route.box[0] + route.box[2]) <= h * 2)
    || (eitherSide && text.box[0] + text.box[2] <= route.box[0] && route.box[0] - (text.box[0] + text.box[2]) <= h * 2);
}
function displayEvidence(texts: ArText[], d: ArDetection, others: ArBox[]): ArText[] {
  const out: ArText[] = [];
  for (const t of texts) {
    if (!(Number.isFinite(t.score) && t.score >= 0.3) || isEmptyBox(t.box)) continue;
    const cx = midX(t.box), cy = midY(t.box);
    if (!containsPoint(d.box, cx, cy) || !inDisplayBand(t, d) || others.some((o) => containsPoint(o, cx, cy))) continue;
    const i = out.findIndex((o) => o.text === t.text && iou(o.box, t.box) > 0.5);
    if (i < 0) out.push(t);
    else if (t.score > out[i].score) out[i] = t;
  }
  return out.slice(0, 24);
}
function read(texts: ArText[], d: ArDetection, others: ArBox[], at: number, frameId: string, eitherSide = true): ArReading {
  const assoc = texts.filter((t) => t.score >= 0.7 && associated(t, d, others));
  const raw = assoc.map((t) => t.text), rows = assoc.filter((t) => inDisplayBand(t, d));
  for (const route of rows.filter((t) => ROUTE.test(t.text))) {
    const neighbours: ArText[] = [];
    for (const c of rows.filter((t) => adjacentDestination(t, route, eitherSide))) {
      if (!eitherSide || !neighbours.some((n) => normalize(n.text) === normalize(c.text) && iou(n.box, c.box) > 0.5)) {
        neighbours.push(c);
      }
    }
    if (neighbours.length === 1) {
      const nb = neighbours[0];
      rows.push({ text: `${route.text} ${nb.text}`, box: union(route.box, nb.box), score: Math.min(route.score, nb.score) });
    }
  }
  const pairs: [string, string][] = [];
  for (const item of rows) {
    const mp = inDisplayBand(item, d) ? PAIR.exec(item.text) : null;
    const ms = eitherSide && PAIR.test(item.text) ? SUFFIX.exec(item.text) : null;
    if (mp && hasLetter(mp[2])) pairs.push([normalize(mp[1]).replace(/ /g, ''), normalize(mp[2])]);
    if (ms && hasLetter(ms[1])) pairs.push([normalize(ms[2]).replace(/ /g, ''), normalize(ms[1])]);
  }
  const unique = new Set(pairs.map((p) => `${p[0]}|${p[1]}`)), one = unique.size === 1;
  const frameQuality = (0.7 + 0.3 * Math.min(1, Math.max(0, d.score) / 0.6))
    * (0.8 + 0.2 * Math.min(1, Math.max(0, d.box[3]) / 0.3));
  return {
    frameId,
    at,
    line: one ? pairs[0][0] : null,
    destination: one ? pairs[0][1] : null,
    outOfService: raw.some((v) => CLOSED.some((c) => normalize(v).includes(c))),
    ambiguous: unique.size > 1,
    raw,
    observed: displayEvidence(texts, d, others),
    frameQuality,
  };
}
const RANKED_FRAMES = 3, CONSENSUS_MIN = 0.35, SINGLE_FRAME_MIN = 0.6;
function credibleContradiction(r: ArReading, expected: ArExpectation) {
  const lk = r.line != null ? lineKey(r.line) : null;
  if (lk != null && (!isRouteToken(lk) || !/\d/.test(lk) || lk.replace(/^[a-z]+/, '').startsWith('0'))) return false;
  if (r.destination == null) return lk != null;
  const ws = words(r.destination), expectedLine = lineKey(expected.line), obs = ws.join('');
  if (obs.replace(/[^a-z]/g, '').length < 3 || ws[0] === 'via' || ws[0] === 'uber') return false;
  if (lk == null || lk === expectedLine || confusionKey(lk) === confusionKey(expectedLine)) {
    const prefix = obs.length >= 4 && weightedVariants(expected.destination).some((v) => v.words.join('').startsWith(obs));
    return !(destinationSimilarity(r.destination, expected.destination) >= 0.6 || prefix);
  }
  return true;
}
function boardEvidence(readings: ArReading[], expected: ArExpectation, positions?: Record<string, number>) {
  const own: ArCandidate = { line: expected.line, destination: expected.destination, vias: expected.vias, isExpected: true };
  const alts = (expected.board || []).filter((c) => !c.isExpected && !sameDisplay(c, own)), candidates = [own, ...alts];
  const ev = {
    expectedFrames: [] as number[],
    other: null as ArCandidate | null,
    split: false,
    acceptedExpected: false,
    basis: null as ArBasis | null,
    confidence: null as number | null,
    frames: 0,
  };
  const scored: { candidate: ArCandidate; confidence: number }[] = [], seen = new Set<string>();
  const candKey = candidates.map((c) => `${identity(c)}@${Math.round((c.rank ?? 0) * 10)}`).join(';');
  const posKey = Object.keys(positions || {}).sort().map((k) => `${k}=${Math.trunc(positions![k] * 100)}`).join(';');
  const suffix = `${candKey}|${posKey}`;
  for (const r of readings) {
    const texts = !r.observed.length || seen.has(r.frameId) ? [] : alts.length ? r.observed : r.observed.filter((t) => t.score >= 0.7);
    if (!texts.length) continue;
    seen.add(r.frameId);
    const m = memo(matchCache, 64, `${r.frameId}|${suffix}`, () => match(texts, candidates, positions), true);
    if (!m.best) continue;
    if (!alts.length) {
      if (m.outcome === 'matched' && m.best.line === 'exact' && m.best.destination >= 0.85) ev.expectedFrames.push(r.at);
    } else if (m.outcome === 'ambiguous' && m.notYours) {
      scored.push({ candidate: m.notYours.candidate, confidence: m.notYours.confidence * r.frameQuality });
    } else if (m.outcome === 'matched') {
      scored.push({ candidate: m.best.candidate, confidence: m.confidence * r.frameQuality });
    }
  }
  if (!alts.length || !scored.length) return ev;
  const top = scored.slice().sort((a, b) => b.confidence - a.confidence).slice(0, RANKED_FRAMES);
  const votes = new Map<string, { candidate: ArCandidate; count: number; best: number; least: number }>();
  for (const t of top) {
    const k = identity(t.candidate), v = votes.get(k) || { candidate: t.candidate, count: 0, best: 0, least: 1 };
    votes.set(k, { candidate: v.candidate, count: v.count + 1, best: Math.max(v.best, t.confidence), least: Math.min(v.least, t.confidence) });
  }
  const L = [...votes.values()].sort((a, b) => b.count - a.count || b.best - a.best)[0];
  const rival = Math.max(0, ...top.filter((t) => identity(t.candidate) !== identity(L.candidate)).map((t) => t.confidence));
  const settle = (c: ArCandidate, basis: ArBasis, confidence: number) => {
    const frames = scored.filter((s) => identity(s.candidate) === identity(c)).length;
    Object.assign(ev, c.isExpected ? { acceptedExpected: true } : { other: c }, { basis, confidence, frames });
  };
  if (L.count >= 2 && L.least >= CONSENSUS_MIN) {
    if (rival >= L.best * 0.8) ev.split = true;
    else settle(L.candidate, 'consensus', L.best);
  } else if (top[0].confidence >= SINGLE_FRAME_MIN) {
    const contested = scored.some((s) => identity(s.candidate) !== identity(top[0].candidate) && s.confidence >= top[0].confidence * 0.5);
    if (contested) ev.split = true;
    else settle(top[0].candidate, 'best_single_frame', top[0].confidence);
  }
  return ev;
}
function decide(readingsIn: ArReading[], lastSeen: number, expected: ArExpectation | null, now: number, positions?: Record<string, number>) {
  const ans = (state: ArDecisionState, reason: string, extra?: Partial<ArDecision>): ArDecision => ({ state, reason, ...extra });
  const framesOf = (rs: ArReading[]) => new Set(rs.map((r) => r.frameId)).size;
  if (!expected?.line || !expected.destination) return ans('unknown', 'missing_journey_display');
  if (!(now >= lastSeen && now - lastSeen < 0.8)) return ans('unknown', 'track_stale');
  const readings = readingsIn.filter((r) => r.at <= now && now - r.at <= 2), latest = readings[readings.length - 1];
  if (!latest || now - latest.at >= 0.8) return ans('unknown', 'display_stale');
  if (readings.some((r) => r.outOfService)) return ans('wrong', 'out_of_service', { frames: framesOf(readings.filter((r) => r.outOfService)) });
  if (readings.some((r) => r.ambiguous)) return ans('unknown', 'ambiguous_display');
  const line = normalize(expected.line).replace(/ /g, ''), destination = normalize(expected.destination);
  const board = boardEvidence(readings, expected, positions);
  const withBasis = (d: ArDecision) => (board.basis ? { ...d, basis: board.basis, confidence: board.confidence, frames: board.frames } : d);
  if (board.other) {
    const o = board.other;
    const shortTurn = !o.group && lineKey(o.line) === lineKey(expected.line)
      && (expected.stopsBefore || []).some((s) => sameDestination(s, o.destination));
    const reason = shortTurn ? 'display_short_turn_before_alighting' : 'display_matches_other_departure';
    return withBasis(ans('wrong', reason, { other: o, observed: `${o.line} ${o.destination}` }));
  }
  if (board.split) return ans('unknown', 'display_matches_several_departures');
  if (board.acceptedExpected) return withBasis(ans('match', 'display_matches'));
  const ef = board.expectedFrames;
  if (ef.length >= 3 && latest.at - ef[0] >= 0.8 && ef[ef.length - 1] === latest.at) return ans('match', 'display_matches', { frames: ef.length });
  const differing = readings.filter((r) => (r.line != null && r.line !== line) || (r.destination != null && r.destination !== destination));
  if (differing.length) {
    if (ef.length) return ans('unknown', 'insufficient_temporal_evidence');
    const credible = differing.filter((r) => credibleContradiction(r, expected)), frames = framesOf(credible);
    if (frames < 2) return ans('unknown', 'display_conflict_unconfirmed');
    const stops = (expected.stopsBefore || []).map(normalize);
    const turning = framesOf(credible.filter((r) => r.line === line && r.destination != null && stops.includes(r.destination)));
    return turning >= 2
      ? ans('wrong', 'display_short_turn_before_alighting', { frames: turning })
      : ans('wrong', 'wrong_line_destination_or_short_working', { frames });
  }
  if (latest.line == null || latest.destination == null) {
    return ans('unknown', ef.length ? 'insufficient_temporal_evidence' : 'display_unreadable');
  }
  const complete = readings.filter((r) => r.line === line && r.destination === destination), frames = framesOf(complete);
  return frames < 3 || latest.at - complete[0].at < 0.8
    ? ans('unknown', 'insufficient_temporal_evidence')
    : ans('match', 'display_matches', { frames });
}
function decisionText(d: ArDecision, expected: ArExpectation | null): string {
  const want = expected ? `${expected.line} to ${expected.destination}` : 'your ride';
  if (d.state === 'match') {
    return d.basis === 'best_single_frame' ? `Looks like your ${want} · check the display` : `This is your ${want}`;
  }
  if (d.state === 'wrong') {
    if (d.observed) return `This is the ${d.observed.replace(' ', ' to ')} · not yours`;
    return d.reason === 'out_of_service' ? 'Not in service' : 'Not your ride';
  }
  return 'Reading the display…';
}
export const ARCORE = {
  words, canonical, lineKey, isRouteToken, confusionKey, weightedVariants, similarity, destinationSimilarity, sameDisplay, sameDestination,
  identity, normalize, match, read, decide, decisionText, credibleContradiction, iou, options: OPTIONS,
};
