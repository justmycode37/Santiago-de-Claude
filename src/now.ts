import { makeClock } from './clock.ts';
import { fromSwiss } from './swiss-time.ts';

type Page = { location?: { search: string; href: string }; history?: { state: unknown; replaceState(s: unknown, u: string, url: string): void } };
const page = globalThis as Page;
const param = page.location && page.history ? new URLSearchParams(page.location.search).get('clock') : null;
if (param != null) {
  try {
    const u = new URL(page.location!.href);
    u.searchParams.delete('clock');
    page.history!.replaceState(page.history!.state, '', u.pathname + u.search + u.hash);
  } catch {}
}

export const CLOCK = makeClock({ now: () => Date.now(), perf: () => performance.now(), param, fromSwiss });
export const nowMs = () => CLOCK.nowMs(), nowS = () => CLOCK.nowS();
export const engineNow = () => CLOCK.engineNow(), toNow = (phoneMs: number) => phoneMs + CLOCK.offset();
