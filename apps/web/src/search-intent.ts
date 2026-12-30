import { rulesNow } from './rules.ts';

// The editor may be open before the module is ready. Only schedule work at that boundary.
// Once a query has started, normalization and ranking always come from the same Rust instance.
export function intent<T>(question: object): T | undefined {
  return rulesNow()?.<T>('search-intent', question);
}

export function normalized<T>(question: object): T {
  return rulesNow()!<T>('search-intent', question);
}

export const engineQuery = (text: string) =>
  normalized<{ asks: string[]; stopAsked: boolean; platform: string | null }>({ parse: text });

export const remoteOf = (text: string) => normalized<{ text: string }>({ near: text }).text;
export const fold = (s: string | number) => normalized<string>({ fold: String(s) });

export const flow = <T>(event: object) => intent<T>({ flow: event });
export interface SearchPlan {
  active: boolean;
  delay: number;
  pause: number;
  ahead: number | null;
  preview: boolean;
  paint: number;
  stationMs: number;
  placesMs: number;
  intent: ReturnType<typeof engineQuery>;
  limit: number;
}
export const beginSearch = (text: string, edit: object = {}) => flow<SearchPlan>({ begin: { text, ...edit } });
interface Status {
  accept: boolean;
  partial: boolean;
  done: boolean;
  retryOnline: boolean;
  message: 'searching' | 'noConnection' | 'noResults' | 'unavailable';
}
export function response(ticket: number, current: number, scope: string, active: string | null, progress?: object) {
  return flow<Status>({ response: { ticket, current, scope, active, progress } });
}
export function selection(select: object) {
  return flow<{ action: string; collapsed: number; map: boolean }>({ select });
}

/** A failed source must not hold up the other rows. The underlying local index can finish opening. */
export function withinSearch<T>(answer: Promise<T>, ms: number): Promise<T> {
  return new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('Search timed out')), ms);
    answer.then(resolve, reject).finally(() => clearTimeout(timeout));
  });
}
