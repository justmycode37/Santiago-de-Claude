// Keeps the map round where they are and along the journey they follow, for tunnels, mountains and abroad. Rust says which files these are and when a
// place is worth it (engine/rust/crates/rules/src/map_files.rs); the service worker has them, loads them and forgets them (src/sw/sw.ts).
import * as mapFiles from '../mapfiles-wire.ts';
import { loadRules, type Rules } from '../rules.ts';
import { textKey } from '../store.ts';
import type { Fix } from '../gps-filter.ts';
import { onAccess, onFix, type Access } from './geo-core.ts';
import { journey } from './state.ts';
import type { JourneyStep } from './journey-steps.ts';

type Ahead = 'place' | 'journey';
const REPLY_MS = 30_000;
/** The browser had said that the page may know the position: when it says so no more, that was taken back. */
const GRANTED = textKey('map-granted-v1');
let policy: mapFiles.Policy | undefined,
  stay: mapFiles.Stay | null = null,
  place: string | null = null,
  followed = '';
const turn: Record<Ahead, number> = { place: 0, journey: 0 };

/** False too without a worker, or with one that does not know the question (the last version's). */
const tell = (message: object): Promise<boolean> =>
  new Promise((done) => {
    const worker = navigator.serviceWorker?.controller;
    if (!worker) return done(false);
    const { port1, port2 } = new MessageChannel(),
      end = (said: boolean) => (clearTimeout(timer), port1.close(), done(said)),
      timer = setTimeout(() => end(false), REPLY_MS);
    port1.onmessage = (e) => end(e.data === true);
    worker.postMessage(message, [port2]);
  });
const policyOf = (rules: Rules) => (policy ??= mapFiles.policy(rules, { located: true }));
const isDear = () =>
  navigator.onLine === false || !!(navigator as { connection?: { saveData?: boolean } }).connection?.saveData;

/** One after the other: the service is for everybody. False: not all could be had, or something else is wanted by now. */
async function keep(shelf: Ahead, files: mapFiles.Wanted[], afterS: number): Promise<boolean> {
  const mine = ++turn[shelf];
  await new Promise((r) => setTimeout(r, afterS * 1000)); // (after what is seen)
  for (const { address } of files)
    if (mine !== turn[shelf] || isDear() || !(await tell({ mapAhead: { shelf, address } }))) return false;
  return mine === turn[shelf] && tell({ mapOnly: { shelf, addresses: files.map((f) => f.address) } });
}

async function here({ ll: [lon, lat], speed, simulated }: Fix) {
  if (simulated) return;
  const rules = await loadRules(),
    round = mapFiles.place(rules, { at: { lat, lon }, key: place, now: performance.now() / 1000, speed, stay });
  [stay, place] = [round.stay, round.key];
  if (!round.files) return;
  const asked = turn.place + 1;
  if (!(await keep('place', round.files, policyOf(rules).placeAfterS)) && asked === turn.place) place = null; // (again with the next fix)
}

const points = (line: readonly LngLat[]) => line.map(([lon, lat]) => ({ lat, lon }));
export const partsOf = (steps: readonly JourneyStep[]): mapFiles.Journey => ({
  rides: steps.flatMap((s) => (s.type === 'ride' ? [points(s.path)] : [])),
  walks: steps.flatMap((s) => (s.lines ?? []).map(points)),
  stops: steps.flatMap((s) => (s.type === 'ride' ? points([s.depLL, s.arrLL].filter((p) => p !== null)) : [])),
});
async function follow() {
  if (!document.body.classList.contains('following') || !journey.steps.length) return;
  const rules = await loadRules(),
    files = mapFiles.journey(rules, partsOf(journey.steps)),
    key = files.map((f) => f.name).join();
  if (!files.length || key === followed) return;
  followed = key;
  const asked = turn.journey + 1;
  if (!(await keep('journey', files, policyOf(rules).journeyAfterS)) && asked === turn.journey) followed = '';
}

async function access(now: Access) {
  if (now === 'prompt' && !GRANTED.get()) return; // (never asked, or asked anew each time: the answer comes)
  const located = now === 'granted' || now === 'here';
  if (now === 'granted') GRANTED.set('1');
  if (!located) {
    turn.place++;
    [stay, place] = [null, null];
  }
  // (what the worker does not hear now it is told at the next start)
  await navigator.serviceWorker?.ready;
  const told = await tell({ mapAccess: { located, nothing: policyOf(await loadRules()).nothing } });
  if (!located && told) GRANTED.remove();
}

const quietly = (p: Promise<unknown>) => void p.catch((e) => console.warn('The map is not kept', e));
export function start() {
  if (!navigator.serviceWorker) return;
  let last: Promise<unknown> = Promise.resolve();
  onAccess((now) => quietly((last = last.catch(() => {}).then(() => access(now)))));
  onFix((fix) => quietly(here(fix)));
  const look = () => quietly(follow());
  new MutationObserver(look).observe(document.body, { attributes: true, attributeFilter: ['class'] });
  addEventListener('app:route-drawn', look);
  addEventListener('online', look);
  look();
}
