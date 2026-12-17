import { makeClock } from './clock.ts';
import { fromSwiss } from './swiss-time.ts';

const page = globalThis as {
  location?: { search: string; href: string };
  history?: { state: unknown; replaceState(state: unknown, unused: string, url: string): void };
};
const param = page.location && page.history ? new URLSearchParams(page.location.search).get('clock') : null;
if (param != null) {
  try {
    const u = new URL(page.location!.href);
    u.searchParams.delete('clock');
    page.history!.replaceState(page.history!.state, '', u.pathname + u.search + u.hash);
  } catch { /* ignore */ }
}

export const CLOCK = makeClock({ now: () => Date.now(), perf: () => performance.now(), param, fromSwiss });
export const nowMs = () => CLOCK.nowMs();
export const nowS = () => CLOCK.nowS();
export const engineNow = () => CLOCK.engineNow();
export const toNow = (phoneMs: number) => phoneMs + CLOCK.offset();
