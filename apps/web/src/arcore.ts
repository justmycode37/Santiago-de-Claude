// DOM-free AR display matcher and temporal vehicle decision engine (boxes are [x, y, w, h] normalised 0–1).
export type ArBox = [number, number, number, number];
export interface ArText {
  text: string;
  box: ArBox;
  score: number;
}
export interface ArDetection {
  box: ArBox;
  score: number;
}
export interface ArCandidate {
  line: string;
  destination: string;
  vias?: string[];
  isExpected?: boolean;
  rank?: number;
  group?: ArCandidate[];
}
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
export interface ArExpectation {
  line: string;
  destination: string;
  vias?: string[];
  board?: ArCandidate[];
  stopsBefore?: string[];
}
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
type ArLineEvidence = keyof typeof LINE_TERM;
interface ArCandidateScore {
  candidate: ArCandidate;
  destination: number;
  line: ArLineEvidence;
  observed: string;
  ocrScore: number;
  position: number;
  total: number;
}
const mid = (b: ArBox, i: 0 | 1) => b[i] + b[i + 2] / 2,
  isEmptyBox = (b: ArBox) => !(b[2] > 0 && b[3] > 0);
const containsPoint = (b: ArBox, x: number, y: number) => x >= b[0] && x < b[0] + b[2] && y >= b[1] && y < b[1] + b[3];
const containsBox = (o: ArBox, i: ArBox) =>
  !isEmptyBox(i) && i[0] >= o[0] && i[1] >= o[1] && i[0] + i[2] <= o[0] + o[2] && i[1] + i[3] <= o[1] + o[3];
const iou = (a: ArBox, b: ArBox) =>
  ((x, y) => ((ar) => (ar ? ar / Math.max(1e-6, a[2] * a[3] + b[2] * b[3] - ar) : 0))(x > 0 && y > 0 ? x * y : 0))(
    Math.min(a[0] + a[2], b[0] + b[2]) - Math.max(a[0], b[0]),
    Math.min(a[1] + a[3], b[1] + b[3]) - Math.max(a[1], b[1]),
  );
const OPTIONS = { containsBox, notYours: true },
  CONFUSION: Record<string, string> = { o: '0', i: '1', l: '1', s: '5', b: '8', z: '2', g: '6' };
const ABBREVIATIONS: Record<string, string> = {
  bhf: 'bahnhof',
  bf: 'bahnhof',
  bahnhf: 'bahnhof',
  hbf: 'hauptbahnhof',
  hb: 'hauptbahnhof',
  str: 'strasse',
  pl: 'platz',
  stn: 'station',
};
const GENERIC_STOP = new Set(
  'endstation busendstation tramendstation bahnhof post dorf zentrum schleife station gare stazione'.split(' '),
);
const DROPPED_TERMINUS = new Set('endstation busendstation tramendstation schleife post dorf'.split(' '));
const IGNORED = new Set('bernmobil hybrid postauto sbb bls vbz bvb tpg tl rbs linie line ligne'.split(' ')),
  VIA = new Set('via uber ia vla vio va ria wia'.split(' '));
const fold = (s: string) =>
  String(s)
    .replace(/ß/g, 'ss')
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase();
const wordCache = new Map<string, string[]>(),
  variantCache = new Map<string, { words: string[]; weight: number }[]>(),
  matchCache = new Map<string, ReturnType<typeof match>>();
function memo<V>(cache: Map<string, V>, max: number, key: string, compute: () => V, evictOldest = false): V {
  if (cache.has(key)) return cache.get(key)!;
  if (cache.size > max) evictOldest ? cache.delete(cache.keys().next().value!) : cache.clear();
  return cache.set(key, compute()).get(key)!;
}
const words = (value: string) =>
  memo(wordCache, 4096, value, () =>
    fold(value)
      .split(/[^a-z0-9]+/)
      .filter(Boolean)
      .flatMap((w) => /^(\d{1,3})([a-z]{3,})$/.exec(w)?.slice(1) || [w])
      .flatMap((w) => (w.length > 4 && w.endsWith('bhf') ? [w.slice(0, -3), 'bahnhof'] : [ABBREVIATIONS[w] || w])),
  );
const canonical = (v: string) => words(v).join(' '),
  isRouteToken = (w: string) => /^[a-z]{0,2}\d{1,3}[a-z]?$/.test(w);
const lineKey = (line: string) =>
  words(line)
    .join('')
    .replace(/^(?:bus|tram|nfb|nft|b|t)(?=\d{1,3}[a-z]?$)/, '');
const confusionKey = (t: string) => t.replace(/[oilsbzg]/g, (c) => CONFUSION[c]);
const weightedVariants = (destination: string) =>
  memo(variantCache, 512, destination, () => {
    const out: { words: string[]; weight: number }[] = [],
      at = destination.indexOf(',');
    const add = (w: string[], weight: number) => {
      if (w.length && !out.some((v) => v.words.join(' ') === w.join(' '))) out.push({ words: w, weight });
    };
    add(words(destination), 1);
    if (at >= 0) {
      const loc = words(destination.slice(0, at)),
        stop = words(destination.slice(at + 1)),
        hasAll = (s: Set<string>) => s.has(stop.join('')) || stop.every((w) => s.has(w));
      if (loc.length >= 2) add([...loc.slice(1), ...stop], 1);
      if (hasAll(GENERIC_STOP) && hasAll(DROPPED_TERMINUS)) add(loc, 0.92);
      add(stop, hasAll(GENERIC_STOP) ? 0.75 : 1);
    }
    return out;
  });
const COST = new Float64Array(16384).fill(1);
for (let i = 0; i < 128; i++) COST[i * 128 + i] = 0;
for (const [pairs, v] of [
  ['ao ce ft bh hn il uv vw uw mw mn eo co', 0.5],
  ['o0 i1 l1 il s5 b8 z2 g6', 0],
] as const)
  for (const p of pairs.split(' '))
    COST[p.charCodeAt(0) * 128 + p.charCodeAt(1)] = COST[p.charCodeAt(1) * 128 + p.charCodeAt(0)] = v;
const toBytes = (s: string) => Array.from(s, (c) => c.charCodeAt(0) & 127);
let prevRow = new Float64Array(64),
  curRow = new Float64Array(64);
function similarityBytes(x: number[], y: number[]) {
  if (!x.length || !y.length) return x.length === y.length ? 1 : 0;
  if (prevRow.length <= y.length) [prevRow, curRow] = [new Float64Array(y.length + 1), new Float64Array(y.length + 1)];
  let prev = prevRow,
    cur = curRow;
  for (let j = 0; j <= y.length; j++) prev[j] = j;
  for (let i = 1; i <= x.length; i++, [prev, cur] = [cur, prev])
    for (let j = 1, row = x[i - 1] * 128 + (cur[0] = i) - i; j <= y.length; j++)
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + COST[row + y[j - 1]]);
  [prevRow, curRow] = [prev, cur];
  return 1 - prev[y.length] / Math.max(x.length, y.length);
}
const similarity = (a: string, b: string) => similarityBytes(toBytes(words(a).join('')), toBytes(words(b).join('')));
const destinationSimilarity = (a: string, b: string) =>
  Math.max(
    0,
    ...weightedVariants(a).flatMap((x) =>
      weightedVariants(b).map((y) => similarity(x.words.join(''), y.words.join(''))),
    ),
  );
const hasLetter = (s: string) => /\p{L}/u.test(s);
function makeRows(texts: ArText[]) {
  const usable = texts
    .filter((t) => Number.isFinite(t.score) && t.score >= 0.3 && !isEmptyBox(t.box))
    .sort((a, b) => mid(a.box, 1) - mid(b.box, 1));
  const tallest = Math.max(0, ...usable.filter((t) => hasLetter(t.text)).map((t) => t.box[3])),
    groups: ArText[][] = [];
  for (const t of usable)
    ((g) => (g ? g.push(t) : groups.push([t])))(
      groups.find(
        ([r]) =>
          Math.abs(mid(r.box, 1) - mid(t.box, 1)) <= Math.max(r.box[3], t.box[3]) * 0.35 &&
          t.box[3] >= r.box[3] * 0.45 &&
          t.box[3] <= r.box[3] * 2.2,
      ),
    );
  const rows: {
      routeTokens: string[];
      destinationWords: string[];
      weight: number;
      score: number;
      isVia: boolean;
      letterCount: number;
    }[] = [],
    seen = new Set<string>();
  const add = (value: string, height: number, score: number) => {
    const ws = words(value).filter((w) => !IGNORED.has(w)),
      key = ws.join(' ');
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
    if (g.length > 1)
      add(
        g
          .slice()
          .sort((a, b) => a.box[0] - b.box[0])
          .map((t) => t.text)
          .join(' '),
        Math.max(...g.map((t) => t.box[3])),
        Math.min(...g.map((t) => t.score)),
      );
    for (const t of g) add(t.text, t.box[3], t.score);
  }
  return rows;
}
const DESTINATION_ACCEPT = 0.8,
  DESTINATION_ACCEPT_WITH_LINE = 0.7,
  MARGIN_ACCEPT = 0.25,
  UNLISTED_BELOW = 0.5,
  NOT_YOURS_MAX = 3,
  POSITION_WEIGHT = 0.3;
const LINE_TERM = { exact: 0.6, confusable: 0.45, unseen: 0, contradicted: -0.6 } as const,
  LINE_CONF = { exact: 1, confusable: 0.85, unseen: 0.7, contradicted: 0.3 } as const;
const identity = (c: ArCandidate): string =>
  c.group ? 'group:' + c.group.map(identity).sort().join('+') : lineKey(c.line) + '|' + canonical(c.destination);
const isAccepted = (s: ArCandidateScore) =>
  s.destination >= DESTINATION_ACCEPT ||
  (s.destination >= DESTINATION_ACCEPT_WITH_LINE && (s.line === 'exact' || s.line === 'confusable'));
const baseConf = (s: ArCandidateScore) =>
  Math.min(1, s.destination) * LINE_CONF[s.line] * (0.6 + 0.4 * Math.min(1, Math.max(0, s.ocrScore)));
const sameDestination = (a: string, b: string, threshold = 0.9) =>
  weightedVariants(a)
    .filter((v) => v.weight >= 1)
    .some((u) =>
      weightedVariants(b)
        .filter((v) => v.weight >= 1)
        .some((v) => similarity(u.words.join(''), v.words.join('')) >= threshold),
    );
const sameDisplay = (a: ArCandidate, b: ArCandidate) =>
  lineKey(a.line) === lineKey(b.line) && sameDestination(a.destination, b.destination);
function windows(rows: ReturnType<typeof makeRows>) {
  const byStr = new Map<string, { bytes: number[]; text: string; weight: number; score: number }>();
  for (const row of rows) {
    const ws = row.isVia ? row.destinationWords.slice(1) : row.destinationWords,
      weight = (row.isVia ? 0.7 : 1) * row.weight;
    for (let s = 0; s < ws.length; s++)
      for (let e = s, str = ''; e < Math.min(ws.length, s + 6) && (str += ws[e]).length <= 48; e++)
        ((prev) =>
          (!prev || prev.weight < weight || (prev.weight === weight && prev.score < row.score)) &&
          byStr.set(str, { bytes: toBytes(str), text: ws.slice(s, e + 1).join(' '), weight, score: row.score }))(
          byStr.get(str),
        );
  }
  return [...byStr.values()];
}
function score(
  c: ArCandidate,
  wins: ReturnType<typeof windows>,
  routeTokens: string[],
  position: number,
): ArCandidateScore {
  const vs = [
    ...weightedVariants(c.destination),
    ...(c.vias || [])
      .slice(0, 4)
      .flatMap(weightedVariants)
      .map((v) => ({ words: v.words, weight: v.weight * 0.9 })),
  ];
  let best = 0,
    observed = '',
    ocrScore = 1;
  for (const v of vs)
    ((target) => {
      for (const w of target.length ? wins : []) {
        const weight = v.weight * w.weight,
          a = w.bytes.length,
          b = target.length;
        const sim =
          a <= b * 2 + 4 && (Math.min(a, b) / Math.max(a, b)) * weight > best
            ? similarityBytes(target, w.bytes) * weight
            : 0;
        if (sim > best) [best, observed, ocrScore] = [sim, w.text, w.score];
      }
    })(toBytes(v.words.join('')));
  const key = lineKey(c.line),
    line: ArLineEvidence = !routeTokens.length
      ? 'unseen'
      : routeTokens.includes(key)
        ? 'exact'
        : routeTokens.some((t) => confusionKey(t) === confusionKey(key))
          ? 'confusable'
          : routeTokens.some((t) => t.length < key.length && (key.endsWith(t) || key.startsWith(t)))
            ? 'unseen'
            : 'contradicted';
  return {
    candidate: c,
    destination: best,
    line,
    observed,
    ocrScore,
    position,
    total: best + LINE_TERM[line] + position * POSITION_WEIGHT,
  };
}
function notYours(scores: ArCandidateScore[], best: ArCandidateScore) {
  const own = OPTIONS.notYours ? scores.find((x) => x.candidate.isExpected) : null;
  if (
    !own ||
    best.candidate.isExpected ||
    sameDisplay(best.candidate, own.candidate) ||
    best.line === 'contradicted' ||
    !isAccepted(best)
  )
    return null;
  if (
    own.destination >= UNLISTED_BELOW ||
    own.line === 'exact' ||
    own.line === 'confusable' ||
    best.total - own.total < MARGIN_ACCEPT
  )
    return null;
  const close = scores.filter((x) => best.total - x.total < MARGIN_ACCEPT);
  if (close.some((x) => x.candidate.isExpected || sameDisplay(x.candidate, own.candidate))) return null;
  const kinds = close
    .filter((x, i) => close.findIndex((y) => sameDisplay(x.candidate, y.candidate)) === i)
    .map((x) => x.candidate);
  if (kinds.length > NOT_YOURS_MAX) return null;
  if (kinds.length === 1) return { candidate: kinds[0], confidence: baseConf(best) };
  const sorted = kinds
    .slice()
    .sort(
      (a, b) =>
        (b.rank ?? 0) - (a.rank ?? 0) || lineKey(a.line).localeCompare(lineKey(b.line), undefined, { numeric: true }),
    );
  const same = sorted.every((c) => sameDestination(c.destination, sorted[0].destination));
  return {
    candidate: {
      line: [...new Set(sorted.map((c) => c.line))].join('/'),
      destination: same ? sorted[0].destination : '',
      group: sorted,
    },
    confidence: baseConf(best),
  };
}
function match(texts: ArText[], candidates: ArCandidate[], positions?: Record<string, number>) {
  const none = {
    outcome: 'unreadable' as 'matched' | 'ambiguous' | 'unlisted' | 'unreadable',
    best: null as ArCandidateScore | null,
    runnerUp: null as ArCandidateScore | null,
    margin: 0,
    confidence: 0,
    notYours: null as ReturnType<typeof notYours>,
  };
  const rows = makeRows(texts),
    routeTokens = rows.flatMap((r) => r.routeTokens);
  if (!candidates.length || !(rows.some((r) => r.letterCount >= 3) || routeTokens.length)) return none;
  const byId = new Map<string, ArCandidate>();
  for (const c of candidates)
    if (c.line && c.destination)
      ((k, old) =>
        byId.set(k, {
          ...(!old || (c.isExpected && !old.isExpected) ? c : old),
          rank: Math.max(c.rank ?? 0, old?.rank ?? 0),
        }))(identity(c), byId.get(identity(c)));
  const wins = windows(rows),
    scores = [...byId.entries()]
      .map(([k, c]) => score(c, wins, routeTokens, positions?.[k] || 0))
      .sort((a, b) => b.total - a.total),
    best = scores[0];
  if (!best) return none;
  const runnerUp = scores.slice(1).find((s) => !sameDisplay(s.candidate, best.candidate)) || null,
    margin = best.total - (runnerUp ? runnerUp.total : 0);
  const readable = rows.some((r) => r.letterCount >= 4);
  const outcome =
    isAccepted(best) && best.line !== 'contradicted'
      ? margin >= MARGIN_ACCEPT
        ? 'matched'
        : 'ambiguous'
      : readable && best.destination < UNLISTED_BELOW
        ? 'unlisted'
        : readable
          ? 'ambiguous'
          : 'unreadable';
  const confidence =
    outcome === 'unreadable' ? 0 : baseConf(best) * (0.5 + 0.5 * Math.min(1, Math.max(0, margin) / 0.5));
  return {
    outcome,
    best,
    runnerUp,
    margin,
    confidence,
    notYours: outcome === 'ambiguous' ? notYours(scores, best) : null,
  };
}
const normalize = (v: string) =>
  fold(v)
    .split(/[^\p{L}\p{M}\p{N}]+/u)
    .filter(Boolean)
    .join(' ');
const ROUTE = /^[A-Za-z]{0,2}\s?\d{1,3}$/,
  PAIR = /^\s*([A-Za-z]{0,2}\s?\d{1,3}|[A-Za-z])\s+(.+?)\s*$/,
  SUFFIX = /^\s*(.+?)\s+([A-Za-z]{0,2}\s?\d{1,3})\s*$/;
const CLOSED = [
  'ausser betrieb',
  'außer betrieb',
  'nicht einsteigen',
  'dienstfahrt',
  'extrafahrt',
  'out of service',
  'not in service',
  'depot',
  'garage',
].map(normalize);
const inDisplayBand = (t: ArText, d: ArDetection) => mid(t.box, 1) < d.box[1] + d.box[3] * 0.65;
const overlaps = (a: ArBox, b: ArBox) =>
  a[0] < b[0] + b[2] && b[0] < a[0] + a[2] && a[1] < b[1] + b[3] && b[1] < a[1] + a[3];
const associated = (t: ArText, d: ArDetection, others: ArBox[]) =>
  !isEmptyBox(t.box) && OPTIONS.containsBox(d.box, t.box) && !others.some((o) => overlaps(o, t.box));
const adjacentDestination = (
  t: ArText,
  r: ArText,
  either: boolean,
  h = Math.max(t.box[3], r.box[3]),
  q = t.box[3] / r.box[3],
) =>
  h > 0 &&
  r.box[3] > 0 &&
  q >= 0.5 &&
  q <= 1.8 &&
  hasLetter(t.text) &&
  Math.abs(mid(t.box, 1) - mid(r.box, 1)) <= h * 0.3 &&
  ((t.box[0] >= r.box[0] + r.box[2] && t.box[0] - (r.box[0] + r.box[2]) <= h * 2) ||
    (either && t.box[0] + t.box[2] <= r.box[0] && r.box[0] - (t.box[0] + t.box[2]) <= h * 2));
const displayEvidence = (texts: ArText[], d: ArDetection, others: ArBox[]): ArText[] =>
  texts
    .reduce<ArText[]>((acc, t) => {
      if (!(Number.isFinite(t.score) && t.score >= 0.3) || isEmptyBox(t.box)) return acc;
      const cx = mid(t.box, 0),
        cy = mid(t.box, 1),
        i = acc.findIndex((o) => o.text === t.text && iou(o.box, t.box) > 0.5);
      if (
        containsPoint(d.box, cx, cy) &&
        inDisplayBand(t, d) &&
        !others.some((o) => containsPoint(o, cx, cy)) &&
        (i < 0 || t.score > acc[i].score)
      )
        acc[i < 0 ? acc.length : i] = t;
      return acc;
    }, [])
    .slice(0, 24);
function read(
  texts: ArText[],
  d: ArDetection,
  others: ArBox[],
  at: number,
  frameId: string,
  eitherSide = true,
): ArReading {
  const assoc = texts.filter((t) => t.score >= 0.7 && associated(t, d, others)),
    raw = assoc.map((t) => t.text),
    rows = assoc.filter((t) => inDisplayBand(t, d));
  for (const route of rows.filter((t) => ROUTE.test(t.text))) {
    const nb = rows
      .filter((t) => adjacentDestination(t, route, eitherSide))
      .filter(
        (c, i, arr) =>
          !eitherSide || arr.findIndex((n) => normalize(n.text) === normalize(c.text) && iou(n.box, c.box) > 0.5) === i,
      );
    if (nb.length === 1)
      (([ax, ay, aw, ah], [bx, by, bw, bh]) =>
        ((x, y) =>
          rows.push({
            text: `${route.text} ${nb[0].text}`,
            box: [x, y, Math.max(ax + aw, bx + bw) - x, Math.max(ay + ah, by + bh) - y],
            score: Math.min(route.score, nb[0].score),
          }))(Math.min(ax, bx), Math.min(ay, by)))(route.box, nb[0].box);
  }
  const pairs = rows.flatMap((item): [string, string][] => {
    const mp = inDisplayBand(item, d) ? PAIR.exec(item.text) : null,
      ms = eitherSide && PAIR.test(item.text) ? SUFFIX.exec(item.text) : null;
    return [
      ...(mp && hasLetter(mp[2]) ? [[normalize(mp[1]).replace(/ /g, ''), normalize(mp[2])] as [string, string]] : []),
      ...(ms && hasLetter(ms[1]) ? [[normalize(ms[2]).replace(/ /g, ''), normalize(ms[1])] as [string, string]] : []),
    ];
  });
  const unique = new Set(pairs.map((p) => `${p[0]}|${p[1]}`)),
    one = unique.size === 1;
  return {
    frameId,
    at,
    line: one ? pairs[0][0] : null,
    destination: one ? pairs[0][1] : null,
    outOfService: raw.some((v) => CLOSED.some((c) => normalize(v).includes(c))),
    ambiguous: unique.size > 1,
    raw,
    observed: displayEvidence(texts, d, others),
    frameQuality:
      (0.7 + 0.3 * Math.min(1, Math.max(0, d.score) / 0.6)) * (0.8 + 0.2 * Math.min(1, Math.max(0, d.box[3]) / 0.3)),
  };
}
const RANKED_FRAMES = 3,
  CONSENSUS_MIN = 0.35,
  SINGLE_FRAME_MIN = 0.6;
function credibleContradiction(r: ArReading, expected: ArExpectation) {
  const lk = r.line != null ? lineKey(r.line) : null;
  if (lk != null && (!isRouteToken(lk) || !/\d/.test(lk) || lk.replace(/^[a-z]+/, '').startsWith('0'))) return false;
  if (r.destination == null) return lk != null;
  const ws = words(r.destination),
    expectedLine = lineKey(expected.line),
    obs = ws.join('');
  if (obs.replace(/[^a-z]/g, '').length < 3 || ws[0] === 'via' || ws[0] === 'uber') return false;
  return lk != null && lk !== expectedLine && confusionKey(lk) !== confusionKey(expectedLine)
    ? true
    : !(
        destinationSimilarity(r.destination, expected.destination) >= 0.6 ||
        (obs.length >= 4 && weightedVariants(expected.destination).some((v) => v.words.join('').startsWith(obs)))
      );
}
type BoardEv = {
  expectedFrames: number[];
  other?: ArCandidate;
  split?: boolean;
  acceptedExpected?: boolean;
  basis?: ArBasis;
  confidence?: number;
  frames?: number;
};
function boardEvidence(readings: ArReading[], expected: ArExpectation, positions?: Record<string, number>): BoardEv {
  const own: ArCandidate = {
    line: expected.line,
    destination: expected.destination,
    vias: expected.vias,
    isExpected: true,
  };
  const alts = (expected.board || []).filter((c) => !c.isExpected && !sameDisplay(c, own)),
    candidates = [own, ...alts];
  const expectedFrames: number[] = [],
    scored: { candidate: ArCandidate; confidence: number }[] = [],
    seen = new Set<string>();
  const posKey = Object.keys(positions || {})
    .sort()
    .map((k) => `${k}=${Math.trunc(positions![k] * 100)}`)
    .join(';');
  const suffix = `${candidates.map((c) => `${identity(c)}@${Math.round((c.rank ?? 0) * 10)}`).join(';')}|${posKey}`;
  for (const r of readings) {
    const texts =
      !r.observed.length || seen.has(r.frameId)
        ? []
        : alts.length
          ? r.observed
          : r.observed.filter((t) => t.score >= 0.7);
    if (!texts.length) continue;
    seen.add(r.frameId);
    const m = memo(matchCache, 64, `${r.frameId}|${suffix}`, () => match(texts, candidates, positions), true);
    if (!m.best) continue;
    if (!alts.length && m.outcome === 'matched' && m.best.line === 'exact' && m.best.destination >= 0.85)
      expectedFrames.push(r.at);
    const pick = !alts.length
      ? null
      : m.outcome === 'ambiguous'
        ? m.notYours
        : m.outcome === 'matched'
          ? { candidate: m.best.candidate, confidence: m.confidence }
          : null;
    if (pick) scored.push({ candidate: pick.candidate, confidence: pick.confidence * r.frameQuality });
  }
  if (!alts.length || !scored.length) return { expectedFrames };
  const top = scored
    .slice()
    .sort((a, b) => b.confidence - a.confidence)
    .slice(0, RANKED_FRAMES);
  const votes = top.reduce(
    (m, t) =>
      ((k) =>
        ((v) =>
          m.set(k, {
            candidate: v.candidate,
            count: v.count + 1,
            best: Math.max(v.best, t.confidence),
            least: Math.min(v.least, t.confidence),
          }))(m.get(k) || { candidate: t.candidate, count: 0, best: 0, least: 1 }))(identity(t.candidate)),
    new Map<string, { candidate: ArCandidate; count: number; best: number; least: number }>(),
  );
  const L = [...votes.values()].sort((a, b) => b.count - a.count || b.best - a.best)[0];
  const rival = Math.max(
    0,
    ...top.filter((t) => identity(t.candidate) !== identity(L.candidate)).map((t) => t.confidence),
  );
  const res = (c: ArCandidate, basis: ArBasis, confidence: number) => ({
    expectedFrames,
    ...(c.isExpected ? { acceptedExpected: true } : { other: c }),
    basis,
    confidence,
    frames: scored.filter((s) => identity(s.candidate) === identity(c)).length,
  });
  if (L.count >= 2 && L.least >= CONSENSUS_MIN)
    return rival >= L.best * 0.8 ? { expectedFrames, split: true } : res(L.candidate, 'consensus', L.best);
  if (top[0].confidence >= SINGLE_FRAME_MIN)
    return scored.some(
      (s) => identity(s.candidate) !== identity(top[0].candidate) && s.confidence >= top[0].confidence * 0.5,
    )
      ? { expectedFrames, split: true }
      : res(top[0].candidate, 'best_single_frame', top[0].confidence);
  return { expectedFrames };
}
function decide(
  readingsIn: ArReading[],
  lastSeen: number,
  expected: ArExpectation | null,
  now: number,
  positions?: Record<string, number>,
) {
  const ans = (state: ArDecisionState, reason: string, extra?: Partial<ArDecision>): ArDecision => ({
    state,
    reason,
    ...extra,
  });
  const framesOf = (rs: ArReading[]) => new Set(rs.map((r) => r.frameId)).size;
  if (!expected?.line || !expected.destination) return ans('unknown', 'missing_journey_display');
  if (!(now >= lastSeen && now - lastSeen < 0.8)) return ans('unknown', 'track_stale');
  const readings = readingsIn.filter((r) => r.at <= now && now - r.at <= 2),
    latest = readings.at(-1);
  if (!latest || now - latest.at >= 0.8) return ans('unknown', 'display_stale');
  if (readings.some((r) => r.outOfService))
    return ans('wrong', 'out_of_service', { frames: framesOf(readings.filter((r) => r.outOfService)) });
  if (readings.some((r) => r.ambiguous)) return ans('unknown', 'ambiguous_display');
  const line = normalize(expected.line).replace(/ /g, ''),
    destination = normalize(expected.destination),
    board = boardEvidence(readings, expected, positions);
  const withBasis = (d: ArDecision) =>
    board.basis ? { ...d, basis: board.basis, confidence: board.confidence, frames: board.frames } : d;
  if (board.other) {
    const o = board.other,
      shortTurn =
        !o.group &&
        lineKey(o.line) === lineKey(expected.line) &&
        (expected.stopsBefore || []).some((s) => sameDestination(s, o.destination));
    return withBasis(
      ans('wrong', shortTurn ? 'display_short_turn_before_alighting' : 'display_matches_other_departure', {
        other: o,
        observed: `${o.line} ${o.destination}`,
      }),
    );
  }
  if (board.split) return ans('unknown', 'display_matches_several_departures');
  if (board.acceptedExpected) return withBasis(ans('match', 'display_matches'));
  const ef = board.expectedFrames;
  if (ef.length >= 3 && latest.at - ef[0] >= 0.8 && ef.at(-1) === latest.at)
    return ans('match', 'display_matches', { frames: ef.length });
  const differing = readings.filter(
    (r) => (r.line != null && r.line !== line) || (r.destination != null && r.destination !== destination),
  );
  if (differing.length) {
    if (ef.length) return ans('unknown', 'insufficient_temporal_evidence');
    const credible = differing.filter((r) => credibleContradiction(r, expected)),
      frames = framesOf(credible),
      stops = (expected.stopsBefore || []).map(normalize);
    if (frames < 2) return ans('unknown', 'display_conflict_unconfirmed');
    const turning = framesOf(
      credible.filter((r) => r.line === line && r.destination != null && stops.includes(r.destination)),
    );
    return turning >= 2
      ? ans('wrong', 'display_short_turn_before_alighting', { frames: turning })
      : ans('wrong', 'wrong_line_destination_or_short_working', { frames });
  }
  if (latest.line == null || latest.destination == null)
    return ans('unknown', ef.length ? 'insufficient_temporal_evidence' : 'display_unreadable');
  const complete = readings.filter((r) => r.line === line && r.destination === destination),
    frames = framesOf(complete);
  return frames < 3 || latest.at - complete[0].at < 0.8
    ? ans('unknown', 'insufficient_temporal_evidence')
    : ans('match', 'display_matches', { frames });
}
const decisionText = (
  d: ArDecision,
  expected: ArExpectation | null,
  want = expected ? `${expected.line} to ${expected.destination}` : 'your ride',
): string =>
  d.state === 'match'
    ? d.basis === 'best_single_frame'
      ? `Looks like your ${want} · check the display`
      : `This is your ${want}`
    : d.state === 'wrong'
      ? d.observed
        ? `This is the ${d.observed.replace(' ', ' to ')} · not yours`
        : d.reason === 'out_of_service'
          ? 'Not in service'
          : 'Not your ride'
      : 'Reading the display…';
export const ARCORE = {
  words,
  canonical,
  lineKey,
  isRouteToken,
  confusionKey,
  weightedVariants,
  similarity,
  destinationSimilarity,
  sameDisplay,
  sameDestination,
  identity,
  normalize,
  match,
  read,
  decide,
  decisionText,
  credibleContradiction,
  iou,
  options: OPTIONS,
};
