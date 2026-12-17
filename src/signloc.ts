// Matches OCR/typed station sign text against an IndoorModel to produce particle-filter observations.
import type { IndoorCandidate, IndoorEstimate, IndoorFilter, IndoorLandmark, IndoorLandmarkKind, IndoorModel } from './indoorloc.ts';

export interface SignLocParse {
  text: string;
  words: string[];
  platforms: string[];
  ranges: [from: number, to: number][];
  sectors: string[];
  exit: boolean;
  arrows: boolean;
  platformWord: boolean;
  bare?: boolean;
}
export type SignLocKind = IndoorLandmarkKind | 'direction' | 'board';
export interface SignLocObservation { kind: SignLocKind; label: string; candidates: IndoorCandidate[]; strength: number }
export interface SignLocMatch {
  parsed: SignLocParse;
  observations: SignLocObservation[];
  candidates: IndoorCandidate[];
  strength: number;
  explain: string;
}
export interface SignLocDeparture { platform?: string | number | null; line?: string | null; to?: string | null }
export interface SignLocOptions { departures?: SignLocDeparture[] | null }
interface SignPlace { text: string; kind: IndoorLandmarkKind; items: IndoorLandmark[]; n: number }
interface SignIndex {
  plat: Map<string, IndoorLandmark[]>;
  sectors: { ref: string; letters: string; li: number; x: number; y: number }[];
  places: SignPlace[];
}

const PLAT_RE = /^(?:gleise?|gl|voies?|binario|binari|bin|tracks?|perron|quai|kante|platform)$/;
const SEC_RE = /^(?:sektor(?:en)?|secteurs?|settor[ei]|sector)$/;
const EXIT_RE = /^(?:ausgange?|sorties?|uscit[ae]|exit|zugang|acces)$/;
const norm = (s: string | null | undefined) => String(s || '').normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase()
  .replace(/\|/g, 'l').replace(/[^a-z0-9→←↑↓\-–/ ]+/g, ' ').replace(/\s+/g, ' ').trim();
const mk = (p: { x: number; y: number; li: number }, sigma: number, label?: string): IndoorCandidate =>
  label ? { x: p.x, y: p.y, li: p.li, sigma, w: 1, label } : { x: p.x, y: p.y, li: p.li, sigma, w: 1 };
function lev(a: string, b: string) {
  if (a === b) return 0;
  let prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    for (let j = 1; j <= b.length; j++) cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + +(a[i - 1] !== b[j - 1]));
    prev = cur;
  }
  return prev[b.length];
}
function contains(text: string, name: string): number {
  const bare = String(name || '').replace(/\s*\([^)]*\)\s*/g, ' ').trim(), words = text.split(' ');
  let best = 0;
  for (const raw of bare && bare !== name ? [name, bare] : [name]) {
    const n = norm(raw);
    if (n.length < 3) continue;
    if (` ${text} `.includes(` ${n} `)) return 1;
    if (n.length < 5) continue;
    const nw = n.split(' ').length;
    for (let i = 0; i + nw <= words.length; i++) {
      const sub = words.slice(i, i + nw).join(' ');
      best = Math.max(best, 1 - lev(sub, n) / Math.max(sub.length, n.length, 1));
    }
  }
  return best >= 0.82 ? best : 0;
}
function parse(text: string): SignLocParse {
  const t = norm(text), words = t.split(' ').filter(Boolean);
  const out: SignLocParse = {
    text: t, words, platforms: [], ranges: [], sectors: [],
    exit: words.some((w) => EXIT_RE.test(w)), arrows: /[→←↑↓]|->|<-/.test(text), platformWord: false,
  };
  for (let i = 0; i < words.length; i++) {
    const w = words[i];
    if (PLAT_RE.test(w)) {
      out.platformWord = true;
      for (let j = i + 1; j < Math.min(words.length, i + 8); j++) {
        const wj = words[j], m = /^(\d{1,2})(?:[-–/](\d{1,2}))?$/.exec(wj);
        if (m) m[2] && !wj.includes('/') ? out.ranges.push([+m[1], +m[2]]) : out.platforms.push(...(m[2] ? [m[1], m[2]] : [m[1]]));
        else if (w === 'kante' && /^[a-h]$/.test(wj)) out.platforms.push(wj.toUpperCase());
        else if (!['und', 'et', 'e', 'and', '-', '–'].includes(wj)) break;
      }
    } else if (SEC_RE.test(w)) {
      for (let j = i + 1; j < Math.min(words.length, i + 6); j++) {
        const m = /^([a-h])(?:[-–]([a-h]))?$/.exec(words[j]);
        if (!m) break;
        for (let c = m[1].charCodeAt(0); c <= (m[2] || m[1]).charCodeAt(0); c++) out.sectors.push(String.fromCharCode(c).toUpperCase());
      }
    }
  }
  if (!out.platformWord && words.length <= 4) {
    const nums = words.filter((w) => /^\d{1,2}$/.test(w)), lets = words.filter((w) => /^[a-h]$/.test(w));
    if (nums.length === 1 && lets.length) {
      out.platforms.push(nums[0]);
      out.sectors.push(...lets.map((l) => l.toUpperCase()));
      out.bare = true;
    }
  }
  const r = /(?:gleis|gleise|voies?|binari?o?|tracks?)\s+(\d{1,2})\s*[-–]\s*(\d{1,2})/.exec(t);
  if (r && !out.ranges.length) {
    out.ranges.push([+r[1], +r[2]]);
    out.platforms = out.platforms.filter((p) => p !== r[1] && p !== r[2]);
  }
  return { ...out, platforms: [...new Set(out.platforms)], sectors: [...new Set(out.sectors)] };
}
function index(M: IndoorModel & { _signIndex?: SignIndex }): SignIndex {
  if (M._signIndex) return M._signIndex;
  const plat = new Map<string, IndoorLandmark[]>(), sectors: SignIndex['sectors'] = [], named: IndoorLandmark[] = [];
  for (const l of M.landmarks) {
    if (l.kind === 'platform') plat.set(l.text, [...(plat.get(l.text) || []), l]);
    else if (l.kind === 'sector') {
      const [ref, letters = ''] = String(l.text).split(':');
      sectors.push({ ref, letters, li: l.li, x: l.x, y: l.y });
    } else if (l.text) named.push(l);
  }
  const byKey = new Map<string, { text: string; kind: IndoorLandmarkKind; items: IndoorLandmark[]; groups: Set<string>; n: number }>();
  for (const l of named.sort((a, b) => String(b.text).length - String(a.text).length)) {
    const k = norm(l.text);
    if (k.length < 3 || /^\d+$/.test(k)) continue;
    const e = byKey.get(k) || { text: l.text, kind: l.kind, items: [], groups: new Set<string>(), n: 0 };
    e.items.push(l);
    if (!l.group || (!e.groups.has(l.group) && e.groups.add(l.group))) e.n++;
    byKey.set(k, e);
  }
  return (M._signIndex = { plat, sectors, places: [...byKey.values()] });
}
function match(text: string | SignLocParse, M: IndoorModel, opts: SignLocOptions = {}): SignLocMatch {
  const P = typeof text === 'string' ? parse(text) : text, I = index(M), obs: SignLocObservation[] = [];
  const known = (r: string | number) => I.plat.has(String(r));
  const ranged = P.ranges.flatMap(([a, b]) => Array.from({ length: Math.max(0, b - a + 1) }, (_, k) => String(a + k)));
  const listed = [...new Set([...P.platforms, ...ranged])].filter(known);
  if (listed.length && !(P.arrows || P.ranges.length > 0 || listed.length > 2)) {
    const cands = listed.flatMap((ref) => {
      const sec = I.sectors.filter((s) => s.ref === ref && (!P.sectors.length || P.sectors.some((l) => s.letters.includes(l))))
        .map((s) => mk(s, P.sectors.length ? 15 : 35, `platform ${ref}${s.letters ? ' sector ' + s.letters : ''}`));
      return sec.length ? sec : I.plat.get(ref)!.map((p) => mk(p, 40, `platform ${ref}`));
    });
    const secLabel = P.sectors.length ? ', sector ' + P.sectors.join('') : '';
    obs.push({
      kind: 'platform',
      candidates: cands,
      label: `On platform ${listed.join(' or ')}${secLabel}`,
      strength: (P.sectors.length ? 0.9 : 0.75) * (listed.length === 1 ? 1 : 0.7),
    });
  } else if (listed.length) {
    const cands: IndoorCandidate[] = [];
    for (const ref of listed) for (const p of I.plat.get(ref) || []) for (const c of M.nearEdges(p.x, p.y, p.li, 160)) {
      const e = c.e, k = M.ek[e], a = M.ea[e], b = M.eb[e], o = M.li[a] === p.li ? b : M.li[b] === p.li ? a : -1;
      if (k < 1 || k > 3 || M.li[a] === M.li[b] || o < 0) continue;
      const cand = mk({ x: M.x[o], y: M.y[o], li: M.li[o] }, 25, `way to platform ${ref}`);
      if (!cands.some((x) => x.li === cand.li && Math.hypot(x.x - cand.x, x.y - cand.y) < 40)) cands.push(cand);
    }
    const refs = listed.length > 3 ? `${listed[0]}–${listed[listed.length - 1]}` : listed.join(', ');
    if (cands.length) {
      const label = `Sign to platform${listed.length > 1 ? 's' : ''} ${refs}: near the way there`;
      obs.push({ kind: 'direction', label, candidates: cands, strength: 0.35 });
    }
  }
  for (const { text: name, kind, items, n } of I.places) {
    const score = contains(P.text, name);
    if (!score) continue;
    const [sigma, base, tag] = kind === 'exit'
      ? (P.exit ? [60, 0.3, 'Sign to exit'] : [30, 0.5, 'Exit'])
      : kind === 'passage' ? [40, 0.55, 'Passage'] : [25, 0.5, 'Shop/service'];
    obs.push({
      kind,
      label: `${tag} “${name}”${n > 1 ? ` (${n} places)` : ''}`,
      strength: base * score / Math.sqrt(n),
      candidates: items.map((m) => mk(m, sigma, m.text)),
    });
  }
  const dep = (opts.departures || []).find((d) => {
    const line = norm(d.line || '');
    return d.platform && known(d.platform) && d.to && contains(P.text, d.to) && (!line || P.words.includes(line) || P.text.includes(line));
  });
  if (dep) {
    obs.push({
      kind: 'board',
      label: `Departure board: ${dep.line || ''} to ${dep.to} → platform ${dep.platform}`,
      candidates: I.plat.get(String(dep.platform))!.map((p) => mk(p, 45)),
      strength: 0.5,
    });
  }
  obs.sort((a, b) => b.strength - a.strength);
  return {
    parsed: P,
    observations: obs,
    candidates: obs[0]?.candidates || [],
    strength: obs[0]?.strength || 0,
    explain: obs.length ? obs.map((o) => o.label).join(' · ') : 'Nothing on this sign matches this station',
  };
}
const apply = (filter: IndoorFilter, result: SignLocMatch, t: number): IndoorEstimate | null =>
  result.observations.reduce<IndoorEstimate | null>((_, o) => filter.landmark({ t, candidates: o.candidates, strength: o.strength }), null);

export const SIGNLOC = { parse, match, apply, norm };
