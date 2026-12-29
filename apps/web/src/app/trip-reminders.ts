// Android Remind plugin integration: leave alarms, stop alerts, lock-screen progress, and change alerts.
import { SETTINGS } from '../settings.ts';
import { CLOCK, nowMs } from '../now.ts';
import { jsonKey } from '../store.ts';
import { journey, tracking } from './state.ts';
import { fmtTime, journeyEnd, journeyStart, lineLabel, stopName, type JourneyRideStep } from './journey-steps.ts';
import { categoryMode } from '../line-colors.ts';
import { LAYERS } from '../layers.ts';
import { rideTrouble, type RideTrouble } from './ride-trouble.ts';
import { rideName } from '../ride-name.ts';
interface RemindPlugin {
  schedule(o: { id: number; at: number; title: string; body: string; ask?: boolean }): Promise<unknown>;
  cancel(o: { id: number }): Promise<unknown>;
  ongoing?(o: { title: string; body: string; until: number; chip?: string }): Promise<unknown>;
  clearOngoing?(): Promise<unknown>;
  requestPermissions?(o: { permissions: string[] }): Promise<unknown>;
  addListener?(event: 'stopFollowing', fn: () => void): unknown;
}
interface Leave {
  trip: string;
  at: number;
  body: string;
  fireAt: number;
}
// A stop's alarm by its id (ID.stop + the ride's step): its ride, the arrival it was set for and when it comes (page clock); 'skipped': within the
// two minutes as the screen went off (the app had buzzed), 'off': taken back, set again should the ride want one again
interface Stop {
  key: string;
  at: number;
  fire: number;
  state: 'set' | 'skipped' | 'off';
}
type StopRide = JourneyRideStep & { t1: number };
interface Kept {
  leave: Leave | null;
  stops: (Stop & { id: number })[];
}
const plugin = () =>
  (window as unknown as { Capacitor?: { Plugins?: { Remind?: RemindPlugin } } }).Capacitor?.Plugins?.Remind;
export const canRemind = () => !!plugin();
const hush = (p: Promise<unknown> | undefined) => {
    void p?.catch(() => {});
  },
  cancelId = (id: number, p = plugin()) => hush(p?.cancel({ id }));
const ID = { leave: 1, stop: 100, change: 950 },
  LEAD = { leave: 60_000, stop: 120_000, offer: 180_000, move: 30_000, ahead: 120_000 };
const onPhone = (t: number) => Math.round(t - CLOCK.offset()),
  following = () => document.body.classList.contains('following');
const rides = () => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
const fromIdx = () => (tracking.track && !tracking.track.off ? tracking.track.i : 0);
const rideKey = (st: JourneyRideStep) =>
  st.s.legs[0] ? `${st.s.legs[0].tripId}@${st.s.legs[0].serviceDate}` : `${st.t0}`;
// All a notification says, in the app's language: asked for ahead, as one may be due with the screen off. {1}…: names and times, put in after.
const MOVED = {
  Platform: 'The {1} at {2} from {3} leaves from Platform {4}, not {5}.',
  Pier: 'The {1} at {2} from {3} leaves from Pier {4}, not {5}.',
  Bay: 'The {1} at {2} from {3} leaves from Bay {4}, not {5}.',
} as const;
const TEXTS = [
  'Time to leave',
  'Walk to {1}',
  'Walk to your destination',
  'Leave now for the {1} at {2} from {3}',
  'Your ride leaves soon',
  'The {1} at {2} from {3}',
  'Next stop: {1}',
  'Get off the {1} at {2} ({3})',
  'Your trip',
  'Starts {1}',
  'Now',
  'Ride cancelled',
  'Stop skipped',
  'Platform changed',
  'The {1} at {2} from {3} is cancelled. Open the app for another way.',
  'The {1} at {2} from {3} no longer stops at {4}. Open the app for another way.',
  ...Object.values(MOVED),
] as const;
const texts = new Map<string, string>();
let textsIn: string | undefined;
function askTexts() {
  const a = window.APP_LANG,
    code = a?.code;
  if (code !== textsIn) texts.clear(), (textsIn = code);
  for (const en of TEXTS)
    if (!texts.has(en))
      a?.say(en, (t) => {
        if (code === textsIn) texts.set(en, t);
      });
}
function say(en: (typeof TEXTS)[number], ...put: string[]): string {
  if (window.APP_LANG?.code !== textsIn) askTexts();
  const t = texts.get(en); // (not there yet, or one that lost a name: English)
  return (t && put.every((_, i) => t.split(`{${i + 1}}`).length === 2) ? t : en).replace(
    /\{(\d)\}/g,
    (m, i) => put[i - 1] ?? m,
  );
}
const rideDesc = (st: JourneyRideStep) => [lineLabel(st.s.line), fmtTime(st.t0), stopName(st.s.from)] as const;
const noun = (st: JourneyRideStep) =>
  ((m) => (m === 'train' || m === 'cable' ? 'Platform' : m === 'boat' ? 'Pier' : 'Bay'))(
    categoryMode(st.s.line.category),
  );
const stateOf = (st: JourneyRideStep, was?: { plat: string }) => ({
  plat: st.s.from.quay?.label || was?.plat || '',
  trouble: rideTrouble(st.s),
});
const leaveTime = (): number | null =>
  (journey.steps[0]?.type === 'walk' ? journey.steps[0].t0 : rides()[0]?.t0) ?? null;
/** As the native app writes it too (DepartureBridge.kt): its first ride by the name it has in a link, without where one gets off. */
const tripId = (): string | null => {
  const to = journey.dest?.title ?? '',
    ride = rides()[0];
  if (!journey.conn) return null;
  if (!ride) return `${to}|${journey.conn.t0}|`;
  const [station, dep, , line] = rideName(ride.s).split('|');
  return `${to}|${station}@${dep}@${line}|${stopName(ride.s.from)}`;
};
const leaveText = (): { title: string; body: string } =>
  ((ride) =>
    !ride
      ? {
          title: say('Time to leave'),
          body: journey.dest ? say('Walk to {1}', journey.dest.title) : say('Walk to your destination'),
        }
      : journey.steps[0]?.type === 'walk'
        ? { title: say('Time to leave'), body: say('Leave now for the {1} at {2} from {3}', ...rideDesc(ride)) }
        : { title: say('Your ride leaves soon'), body: say('The {1} at {2} from {3}', ...rideDesc(ride)) })(rides()[0]);
const stopKey = (st: JourneyRideStep) => `${rideKey(st)}>${stopName(st.s.to)}`;
// (a number: kept by an older app, its ride not known: to be replaced or taken back)
const keptStop = (x: unknown): [number, Stop][] => {
  if (Number.isInteger(x)) return [[x as number, { key: '', at: 0, fire: Number.MAX_SAFE_INTEGER, state: 'set' }]];
  const k = x as Partial<Stop & { id: number }> | null;
  return k &&
    Number.isInteger(k.id) &&
    typeof k.key === 'string' &&
    typeof k.at === 'number' &&
    typeof k.fire === 'number' &&
    ['set', 'skipped', 'off'].includes(k.state!)
    ? [[k.id!, { key: k.key, at: k.at, fire: k.fire, state: k.state! }]]
    : [];
};
const stopList = (m: Map<number, Stop>) => [...m].map(([id, s]) => ({ id, ...s }));
const KEPT = jsonKey<Kept>('reminders', {
  clean: (saved) =>
    ((o) =>
      o && typeof o === 'object'
        ? {
            leave:
              o.leave && typeof o.leave.trip === 'string' && typeof o.leave.at === 'number'
                ? {
                    trip: o.leave.trip,
                    at: o.leave.at,
                    body: typeof o.leave.body === 'string' ? o.leave.body : '',
                    fireAt: typeof o.leave.fireAt === 'number' ? o.leave.fireAt : onPhone(o.leave.at - LEAD.leave),
                  }
                : null,
            stops: Array.isArray(o.stops) ? stopList(new Map(o.stops.flatMap(keptStop))) : [],
          }
        : undefined)(saved as { leave?: Partial<Leave> | null; stops?: unknown } | null),
  default: () => ({ leave: null, stops: [] }),
  empty: (k) => !k.leave && !k.stops.length,
});
const S = {
  leave: null as Leave | null,
  stops: new Map<number, Stop>(),
  busy: false,
  gen: 0,
  ongoing: '',
  lastLine: null as Element | null,
  lastStale: null as string | null,
  pendingStopAck: false,
  asked: false,
};
const seen = new Map<string, { plat: string; trouble: RideTrouble | null }>(),
  told = new Map<string, { i: number; text: string; trouble: RideTrouble | null }>();
const keep = () => KEPT.set({ leave: S.leave, stops: stopList(S.stops) }),
  saveLeave = (next: Leave | null) => ((S.leave = next), keep());
const clearTracked = () => (seen.clear(), told.clear());
export const leaveSet = () => !!S.leave && S.leave.trip === tripId();
export const offerLeave = (now = nowMs()): boolean =>
  ((at) => canRemind() && !!journey.conn && at != null && (at - now > LEAD.offer || (leaveSet() && at > now)))(
    leaveTime(),
  );
export async function toggleLeave(): Promise<'refused' | void> {
  const p = plugin();
  if (!p || S.busy) return;
  if (leaveSet()) return cancelLeave();
  const at = leaveTime(),
    trip = tripId();
  if (at == null || !trip) return;
  const { title, body } = leaveText(),
    mine = ++S.gen,
    fireAt = onPhone(Math.max(nowMs(), at - LEAD.leave));
  S.busy = true;
  const ok = await p.schedule({ id: ID.leave, at: fireAt, title, body }).then(
    () => true,
    () => false,
  );
  S.busy = false;
  if (mine !== S.gen || tripId() !== trip) return (ok && cancelId(ID.leave, p), void (S.leave && saveLeave(null)));
  return ok ? void saveLeave({ trip, at, body, fireAt }) : 'refused';
}
export function syncLeave() {
  const p = plugin(),
    at = leaveTime(),
    now = nowMs();
  if (!S.leave || !p || S.leave.trip !== tripId() || at == null || S.leave.at - LEAD.leave <= now) return;
  const { title, body } = leaveText(),
    fireAt = onPhone(Math.max(now, at - LEAD.leave));
  if (Math.abs(at - S.leave.at) < LEAD.move && body === S.leave.body) return;
  saveLeave({ ...S.leave, at, body, fireAt });
  hush(p.schedule({ id: ID.leave, at: fireAt, title, body, ask: false }));
}
export const plannedTo = (dest: string) => {
  if (S.leave && S.leave.trip.split('|')[0] !== dest) cancelLeave();
};
export const cancelLeave = () => {
  if ((S.gen++, S.leave)) saveLeave(null), cancelId(ID.leave);
};
const cancelStops = () => {
  if (S.stops.size) S.stops.forEach((s, id) => s.state === 'set' && cancelId(id)), S.stops.clear(), keep();
};
function stopRides(): Map<number, { st: StopRide; key: string; want: boolean }> {
  const t = tracking.track,
    from = fromIdx(),
    on = following() && SETTINGS.prefs().alightBuzz && !t?.arrived;
  return new Map(
    journey.steps.flatMap((st, i) =>
      st.type !== 'ride' || st.t1 == null
        ? []
        : [
            [
              ID.stop + i,
              {
                st: st as StopRide,
                key: stopKey(st),
                want: on && i >= from && !(t && !t.off && t.missed === st) && !rideTrouble(st.s),
              },
            ] as const,
          ],
    ),
  );
}
function bookStop(p: RemindPlugin, id: number, st: StopRide, now: number) {
  const fire = Math.max(now, st.t1 - LEAD.stop);
  S.stops.set(id, { key: stopKey(st), at: st.t1, fire, state: 'set' });
  hush(
    p.schedule({
      id,
      at: onPhone(fire),
      title: say('Next stop: {1}', stopName(st.s.to)),
      ask: false,
      body: say('Get off the {1} at {2} ({3})', lineLabel(st.s.line), stopName(st.s.to), fmtTime(st.t1)),
    }),
  );
}
function scheduleStops() {
  const p = plugin(),
    now = nowMs();
  cancelStops();
  if (!p) return;
  for (const [id, { st, key, want }] of stopRides())
    if (want)
      st.t1 - LEAD.stop > now
        ? bookStop(p, id, st, now)
        : S.stops.set(id, { key, at: st.t1, fire: now, state: 'skipped' });
  keep();
}
// New live times while out of sight: each alarm not come yet follows its ride (moved, at once if due, taken back, set again); one that came, or a skipped one, stays.
function moveStops() {
  const p = plugin(),
    now = nowMs(),
    all = stopRides(),
    over = (s: Stop) => s.state === 'skipped' || (s.state === 'set' && s.fire <= now);
  if (!p) return;
  const done = new Map([...S.stops.values()].filter(over).map((s) => [s.key, s]));
  for (const id of new Set([...S.stops.keys(), ...all.keys()])) {
    const r = all.get(id),
      had = S.stops.get(id),
      s = had?.key === r?.key ? had : undefined,
      live = had?.state === 'set' && had.fire > now;
    if (had && !s) S.stops.delete(id); // (another ride in its place: the route updated)
    if (r && !s && done.has(r.key)) S.stops.set(id, done.get(r.key)!); // (its alarm came while it was elsewhere in the trip: remembered here)
    if (
      r?.want &&
      (s ? !over(s) && (s.state === 'off' || Math.abs(r.st.t1 - s.at) > LEAD.move) : !done.has(r.key) && r.st.t1 > now)
    )
      bookStop(p, id, r.st, now);
    else if (live && !(s && r?.want)) {
      if (s) s.state = 'off';
      cancelId(id, p);
    }
  }
  keep();
}
const textOf = (n: Node): string =>
  n.nodeType === Node.TEXT_NODE
    ? (n as Text).data
    : !(n instanceof Element) || n.getAttribute('aria-hidden') === 'true' || n.tagName === 'BUTTON'
      ? ''
      : ` ${[...n.childNodes].map(textOf).join('')} `;
const tidy = (t: string) =>
  t
    .replace(/\s+/g, ' ')
    .replace(/\s+([,.])/g, '$1')
    .replace(/\s*·\s*/g, ' · ')
    .replace(/^[\s·]+|[\s·]+$/g, '');
export const lineText = (line: Element) =>
  [...line.children]
    .map((c) => tidy(textOf(c)))
    .filter(Boolean)
    .join(' · ');
export function syncOngoing(line: Element, stale?: string | null) {
  Object.assign(S, { lastLine: line, lastStale: stale ?? null });
  const p = plugin();
  if (!p?.ongoing || !journey.conn) return;
  if (!SETTINGS.prefs().tripNotice) return clearOngoing();
  const end = journeyEnd(),
    title = `${journey.dest?.title ?? say('Your trip')} · ${fmtTime(end)}`,
    now = nowMs(),
    line1 = lineText(line),
    chip = chipText(now),
    start = journeyStart();
  const early = start - now >= 3600_000 && !/\b\d{1,2}:\d{2}\b|\bmin\b/.test(line1);
  const said = early ? [say('Starts {1}', fmtTime(start)), line1].filter(Boolean).join(' · ') : line1,
    text = said && stale ? `${said} · ${stale}` : said;
  if (!text || title + text + chip === S.ongoing) return;
  S.ongoing = title + text + chip;
  hush(p.ongoing({ title, body: text, until: onPhone(end + 10 * 60_000), chip }));
}
export function chipText(now: number) {
  if (tracking.track?.arrived || now > journeyEnd() + 60_000) return '';
  const st = rides().find((r) => r.t0 != null && r.t1 != null && (now < r.t0 || now <= r.t1));
  if (st && rideTrouble(st.s)) return '';
  const at = st ? (now < st.t0! ? st.t0! : st.t1!) : journeyEnd(),
    m = Math.round((at - now) / 60000);
  return m <= 0 ? say('Now') : m < 60 ? `${m} min` : fmtTime(at);
}
const ackStop = () =>
  S.pendingStopAck &&
  !following() &&
  ((S.pendingStopAck = false), queueMicrotask(() => !following() && hush(plugin()?.clearOngoing?.())));
export const clearOngoing = () => {
  if (S.ongoing) (S.ongoing = ''), hush(plugin()?.clearOngoing?.());
};
export const seeRides = () => {
  if (following() && journey.conn)
    rides().forEach((st) => !seen.has(rideKey(st)) && seen.set(rideKey(st), stateOf(st)));
};
function liveChanged() {
  if (!following() || !journey.conn) return clearTracked();
  const hidden = document.visibilityState === 'hidden',
    now = nowMs(),
    from = fromIdx(),
    keys = new Set<string>();
  let news = false,
    undone = false;
  if (hidden) moveStops();
  journey.steps.forEach((st, i) => {
    if (st.type !== 'ride') return;
    const key = rideKey(st),
      was = seen.get(key),
      is = stateOf(st, was);
    keys.add(key);
    seen.set(key, is);
    const mine = told.get(key)?.trouble,
      off = (is.trouble || mine) === 'to'; // (where you get off matters till you are there)
    if (i < from || st.t0 == null || Math.max(st.t0 + LEAD.ahead, off ? (st.t1 ?? 0) : 0) < now)
      return void told.delete(key);
    if (mine && !is.trouble) told.delete(key), (undone = true);
    if (!hidden || !was) return;
    if (is.trouble && is.trouble !== was.trouble)
      told.set(key, {
        i,
        trouble: is.trouble,
        text:
          is.trouble === 'cancelled'
            ? say('The {1} at {2} from {3} is cancelled. Open the app for another way.', ...rideDesc(st))
            : say(
                'The {1} at {2} from {3} no longer stops at {4}. Open the app for another way.',
                ...rideDesc(st),
                stopName(st.s[is.trouble]),
              ),
      });
    else if (!is.trouble && is.plat && was.plat && is.plat !== was.plat)
      told.set(key, { i, trouble: null, text: say(MOVED[noun(st)], ...rideDesc(st), is.plat, was.plat) });
    else return;
    news = true;
  });
  [seen, told].forEach((m) => [...m.keys()].forEach((k) => !keys.has(k) && m.delete(k)));
  const p = plugin(),
    all = [...told.values()].sort((a, b) => a.i - b.i);
  if (!p || !SETTINGS.prefs().tripNotice || (!news && !undone)) return;
  if (!all.length) return cancelId(ID.change, p);
  hush(
    p.schedule({
      id: ID.change,
      at: Date.now(),
      title: say(
        all.some((x) => x.trouble === 'cancelled')
          ? 'Ride cancelled'
          : all.some((x) => x.trouble)
            ? 'Stop skipped'
            : 'Platform changed',
      ),
      body: all.map((x) => x.text).join(' '),
      ask: false,
    }),
  );
}
export function startedFollowing() {
  cancelLeave();
  S.pendingStopAck = false;
  const p = plugin(),
    prefs = SETTINGS.prefs();
  if (p && !prefs.tripNotice) hush(p.clearOngoing?.());
  if (S.asked || !p?.requestPermissions || !((prefs.tripNotice && p.ongoing) || prefs.alightBuzz)) return;
  S.asked = true;
  void p.requestPermissions({ permissions: ['notifications'] }).then(
    () => ((S.ongoing = ''), S.lastLine && following() && syncOngoing(S.lastLine, S.lastStale)),
    () => {},
  );
}
export const cancelReminders = (alsoLeave = true) => (
  cancelStops(), clearOngoing(), clearTracked(), cancelId(ID.change), alsoLeave && cancelLeave()
);
export function start() {
  const p = plugin();
  if (!p) return;
  askTexts();
  const kept = KEPT.get(),
    row = document.getElementById('setNoticeRow');
  [S.leave, S.stops] = [
    kept.leave && kept.leave.fireAt > Date.now() ? kept.leave : null,
    new Map(kept.stops.map(({ id, ...s }) => [id, s])),
  ];
  if (kept.leave && !S.leave) cancelId(ID.leave, p);
  keep();
  if (document.visibilityState === 'visible') cancelStops();
  hush(p.clearOngoing?.());
  if (row && p.ongoing) row.hidden = false;
  SETTINGS.onChange((patch) => 'tripNotice' in patch && !patch.tripNotice && clearOngoing());
  LAYERS.onChange(() => (askTexts(), ackStop())); // (Settings closed: maybe in another language)
  void p.addListener?.(
    'stopFollowing',
    () => (
      Object.assign(S, { pendingStopAck: true, ongoing: '' }), dispatchEvent(new Event('app:stop-following')), ackStop()
    ),
  );
  document.addEventListener('visibilitychange', () =>
    document.visibilityState === 'hidden'
      ? (askTexts(), scheduleStops(), clearTracked(), seeRides())
      : (cancelStops(), told.clear(), cancelId(ID.change, p)),
  );
  addEventListener('app:live-changed', liveChanged);
}
