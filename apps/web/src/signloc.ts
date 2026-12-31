// Matches OCR/typed station sign text against an IndoorModel to produce particle-filter observations.
import { rulesNow } from './rules.ts';
import type { IndoorCandidate, IndoorEstimate, IndoorFilter, IndoorModel } from './indoorloc.ts';
export interface SignLocParse {
  text: string;
  words: string[];
  platforms: string[];
  ranges: [from: number, to: number][];
  sectors: string[];
  exit: boolean;
  arrows: boolean;
  platformWord: boolean;
  bare: boolean;
}
export type SignLocKind =
  'platform' | 'sector' | 'exit' | 'passage' | 'shop' | 'amenity' | 'prop' | 'direction' | 'board';
export interface SignLocObservation {
  kind: SignLocKind;
  label: string;
  candidates: IndoorCandidate[];
  strength: number;
}
export interface SignLocMatch {
  parsed: SignLocParse;
  observations: SignLocObservation[];
  candidates: IndoorCandidate[];
  strength: number;
  explain: string;
}
export interface SignLocDeparture {
  platform?: string | number | null;
  line?: string | null;
  to?: string | null;
}
export interface SignLocOptions {
  departures?: SignLocDeparture[] | null;
}
function ask<T>(input: object): T | undefined {
  try {
    return rulesNow()?.<T>('sign-match', input);
  } catch {
    return undefined;
  }
}
function empty(): SignLocParse {
  return {
    text: '',
    words: [],
    platforms: [],
    ranges: [],
    sectors: [],
    exit: false,
    arrows: false,
    platformWord: false,
    bare: false,
  };
}
const norm = (text?: string | null) => ask<string>({ op: 'normal', text: text ?? '' }) ?? '';
const parse = (text: string) => ask<SignLocParse>({ op: 'parse', text }) ?? empty();
function match(text: string | SignLocParse, m: IndoorModel, opts: SignLocOptions = {}): SignLocMatch {
  const answer = ask<Pick<SignLocMatch, 'parsed' | 'observations' | 'explain'>>({
    op: 'match',
    station: m.station ?? 0,
    day: m.day,
    ...(typeof text === 'string' ? { text } : { parsed: text }),
    departures: opts.departures?.map(({ platform, line, to }) => ({ platform: platform?.toString(), line, to })),
  });
  if (!answer) return { parsed: empty(), observations: [], candidates: [], strength: 0, explain: '' };
  const first = answer.observations[0];
  return { ...answer, candidates: first?.candidates ?? [], strength: first?.strength ?? 0 };
}
const apply = (filter: IndoorFilter, result: SignLocMatch, t: number): IndoorEstimate | null =>
  result.observations.reduce<IndoorEstimate | null>(
    (_, o) => filter.landmark({ t, candidates: o.candidates, strength: o.strength }),
    null,
  );
export const SIGNLOC = { parse, match, apply, norm };
