// Keeps the map round where they are and along the journey they follow, for tunnels, mountains and abroad. What that is, when a place is worth it, when
// it is tried again and what is given up is decided in Rust (`Ahead` and `Step` in engine/rust/crates/rules/src/map_files.rs); the service worker has the
// files, loads them and forgets them (src/sw/sw.ts). Here it waits, asks the worker and cancels as it is told.
import * as mapFiles from '../mapfiles-wire.ts';
import { loadRules, type Rules } from '../rules.ts';
import type { Fix } from '../gps-filter.ts';
import { noteForgotten, wasTaken } from '../place-kept.ts';
import { onAccess, onFix, type Access } from './geo-core.ts';
import { journey } from './state.ts';
import type { JourneyStep } from './journey-steps.ts';

const REPLY_MS = 30_000;
type Connection = EventTarget & { saveData?: boolean };
let policy: mapFiles.Policy | undefined,
  /** Rust's own, from one question to the next. */
  ahead: mapFiles.Ahead | null = null;
const wanted = new Map<mapFiles.Shelf, mapFiles.Wanted[]>(),
  /** Of each shelf the one that counts, and its wait. */
  work = new Map<mapFiles.Shelf, { turn: number; timer?: ReturnType<typeof setTimeout> }>();

/** False too without a worker, or with one that does not know the question (the last version's). */
const tell = (message: object): Promise<unknown> =>
  new Promise((done) => {
    const worker = navigator.serviceWorker?.controller;
    if (!worker) return done(false);
    const { port1, port2 } = new MessageChannel(),
      end = (said: unknown) => (clearTimeout(timer), port1.close(), done(said)),
      timer = setTimeout(() => end(false), REPLY_MS);
    port1.onmessage = (e) => end(e.data);
    worker.postMessage(message, [port2]);
  });
const policyOf = (rules: Rules) => (policy ??= mapFiles.policy(rules, { located: true }));
const connection = () => (navigator as { connection?: Connection }).connection;
/** Offline, or data is to be saved. */
export const isDear = () => navigator.onLine === false || !!connection()?.saveData;
const quietly = (p: Promise<unknown>) => void p.catch((e) => console.warn('The map is not kept', e));

async function ask(question: (rules: Rules, ahead: mapFiles.Ahead | null) => mapFiles.Step) {
  const rules = await loadRules(),
    step = question(rules, ahead);
  ahead = step.ahead;
  for (const shelf of step.cancel) giveUp(shelf);
  for (const start of step.start) {
    if (start.files) wanted.set(start.shelf, start.files);
    giveUp(start.shelf);
    const mine: { turn: number; timer?: ReturnType<typeof setTimeout> } = { turn: start.turn };
    work.set(start.shelf, mine);
    // (after what is seen)
    mine.timer = setTimeout(
      () => quietly(load(start, rules, () => work.get(start.shelf) === mine)),
      start.afterS * 1000,
    );
  }
}
function giveUp(shelf: mapFiles.Shelf) {
  clearTimeout(work.get(shelf)?.timer);
  work.delete(shelf);
}
async function load({ shelf, turn }: mapFiles.Start, rules: Rules, isMine: () => boolean) {
  const outcome = await keep(shelf, wanted.get(shelf) ?? [], policyOf(rules), isMine);
  if (isMine()) await ask((r, ahead) => mapFiles.ended(r, { ahead, outcome, shelf, turn }));
}
/** One after the other: the service is for everybody. What fails is passed over, but not for ever: the network may be gone. */
async function keep(
  shelf: mapFiles.Shelf,
  files: mapFiles.Wanted[],
  { again, failures }: mapFiles.Policy,
  isMine: () => boolean,
): Promise<mapFiles.Outcome> {
  let failed = 0;
  for (const { address } of files) {
    if (!isMine()) return 'failed';
    const said = await tell({ mapAhead: { shelf, address, again, dear: isDear() } });
    if (said === 'dear') return 'dear';
    if (said !== true && ++failed >= failures) return 'failed';
  }
  if (failed || !isMine()) return 'failed';
  return (await tell({ mapOnly: { shelf, addresses: files.map((f) => f.address) } })) === true ? 'done' : 'failed';
}

async function here({ ll: [lon, lat], speed, simulated }: Fix) {
  if (simulated) return;
  await ask((rules, ahead) => mapFiles.place(rules, { ahead, at: { lat, lon }, now: performance.now() / 1000, speed }));
}

const points = (line: readonly LngLat[]) => line.map(([lon, lat]) => ({ lat, lon }));
export const partsOf = (steps: readonly JourneyStep[]): Omit<mapFiles.Journey, 'ahead'> => ({
  rides: steps.flatMap((s) => (s.type === 'ride' ? [points(s.path)] : [])),
  walks: steps.flatMap((s) => (s.lines ?? []).map(points)),
  stops: steps.flatMap((s) => (s.type === 'ride' ? points([s.depLL, s.arrLL].filter((p) => p !== null)) : [])),
});
/** What `partsOf` goes by: the same lines are the same ways (they are told of each step of the way). */
const linesOf = (steps: readonly JourneyStep[]): readonly unknown[] =>
  steps.flatMap((s) => [...(s.type === 'ride' ? [s.path, s.depLL, s.arrLL] : []), ...(s.lines ?? [])]);
let followed: readonly unknown[] = [];
async function follow() {
  const steps = document.body.classList.contains('following') ? journey.steps : [],
    lines = linesOf(steps);
  if (lines.length === followed.length && lines.every((line, i) => line === followed[i])) return;
  followed = lines;
  await ask((rules, ahead) => mapFiles.journey(rules, { ahead, ...partsOf(steps) }));
}

async function access(now: Access) {
  const isTaken = wasTaken(now);
  if (now === 'prompt' && !isTaken) return; // (never asked, or asked anew each time: the answer comes)
  if (isTaken) await ask((rules, ahead) => mapFiles.forget(rules, { ahead }));
  // (what the worker does not hear now it is told at the next start)
  await navigator.serviceWorker?.ready;
  const { nothing } = policyOf(await loadRules()),
    told = await tell({ mapAccess: { located: !isTaken, nothing } });
  if (isTaken && told === true) noteForgotten();
}

export function start() {
  if (!navigator.serviceWorker) return;
  let last: Promise<unknown> = Promise.resolve();
  onAccess((now) => quietly((last = last.catch(() => {}).then(() => access(now)))));
  onFix((fix) => quietly(here(fix)));
  const look = () => quietly(follow());
  new MutationObserver(look).observe(document.body, { attributes: true, attributeFilter: ['class'] });
  addEventListener('app:route-drawn', look);
  const online = () => isDear() || quietly(ask((rules, ahead) => mapFiles.online(rules, { ahead })));
  addEventListener('online', online);
  connection()?.addEventListener?.('change', online);
  look();
}
