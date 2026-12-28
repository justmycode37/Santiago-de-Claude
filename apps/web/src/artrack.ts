// The local rules follow the vehicles. The page keeps the board, capture log and labels.
import { rulesNow } from './rules.ts';
import {
  openSight,
  sightText,
  type Sight,
  type SightBox as ArBox,
  type SightDeparture,
  type SightTracks,
  type SightReading,
} from './sight.ts';
import { swissHm } from './swiss-time.ts';
import { DueState, wordOf, type DueResponse } from './kante-api.ts';
export type { ArBox };
export interface ArText {
  text: string;
  box: ArBox;
  score: number;
}
/** A departure as a label names it. */
export interface ArCandidate {
  line: string;
  destination: string;
  /** The text fits several about as well: these, the likeliest in view first. */
  group?: ArCandidate[];
}
export interface ArDet {
  box: ArBox;
  score: number;
  cls?: string;
}
export interface ArShift {
  dx: number;
  dy: number;
}
export interface ArBoardEntry {
  tripId?: string;
  serviceDate?: string;
  line: string;
  headsign: string;
  vias?: string[];
  quayId?: string | null;
  quayLabel?: string | null;
  state?: 'approaching' | 'at-stop' | 'departed';
  etaS?: number | null;
  dep?: number | null;
  pickup?: boolean;
  cancelled?: boolean;
  servesTo?: boolean | null;
  live?: boolean;
}
export interface ArBoard {
  at: number;
  entries: ArBoardEntry[];
  complete: boolean;
}
export interface ArRide {
  line: string;
  destination: string;
  vias?: string[];
  mode?: string;
  tripId?: string;
  serviceDate?: string;
  quayId?: string;
  quayLabel?: string;
  stopsBefore?: string[];
  dep?: number;
}
export type ArLabelKind = 'none' | 'neutral' | 'green' | 'red';
export interface ArLabel {
  track: number;
  box: ArBox;
  cls?: string;
  kind: ArLabelKind;
  text: string;
  reason: string;
}
export interface ArEvent {
  at: number;
  type: string;
  [k: string]: unknown;
}
/** Without the shared rules (they are loading, or could not be) it reads nothing. */
export function createArSession(ride: ArRide, onEvent?: (e: ArEvent) => void) {
  const log: ArEvent[] = [];
  let view: SightTracks = { visibleUntil: null, tracks: [], gyro: { on: false, better: 0, worse: 0 } },
    boxes: ArDet[] = [],
    board: ArBoard | null = null,
    lastDetections = -Infinity,
    lastBoardEvent: ArEvent | null = null,
    sight: Sight | null = null;
  const note = (e: ArEvent) => {
    onEvent?.(e);
    log.push(e);
    while (log.length && log[0].at < e.at - 10) log.shift();
  };
  function detections(dets: ArDet[], at: number, shift: ArShift | null = null, pan: number | null = null) {
    if (at <= lastDetections) return note({ at, type: 'detections_dropped', why: 'out_of_order' });
    note({ at, type: 'detections', dets, shift, pan });
    const s = rules();
    if (!s) return;
    view = s.frame(at, dets, shift, pan);
    boxes = dets;
    lastDetections = at;
  }
  function words(texts: ArText[], capturedAt: number, now: number) {
    note({ at: now, type: 'words', capturedAt, texts });
    const s = rules();
    if (!s) return note({ at: now, type: 'words_dropped', why: 'no_rules' });
    listing(now, s);
    view = s.words(now, capturedAt, texts.map(sightText), boardFresh(now) && !!board?.complete);
  }
  const boardFresh = (now: number) => !!board && now - board.at <= 40;
  const isRider = (e: ArBoardEntry) =>
    !!ride.tripId && e.tripId === ride.tripId && (!ride.serviceDate || e.serviceDate === ride.serviceDate);
  const inView = (e: ArBoardEntry, now: number) =>
    !e.live || e.etaS == null || !board
      ? 0.3
      : ((eta) =>
          e.state === 'at-stop'
            ? 1
            : e.state === 'departed' || eta < -60
              ? eta > -120
                ? 0.3
                : 0.1
              : eta <= 60
                ? 0.9
                : eta <= 180
                  ? 0.6
                  : eta <= 300
                    ? 0.3
                    : 0.1)(e.etaS - (now - board.at));
  /** What the displays are compared with: the ride's own first, then the board's. Made ready once for each board. */
  let listed: {
    board: ArBoard | null;
    rows: ArBoardEntry[];
    names: (string | null)[];
  } | null = null;
  function listing(now: number, s: Sight) {
    const valid = board && now - board.at <= 300 ? board : null;
    if (listed && listed.board === valid) return listed;
    const rows = valid?.entries.filter((e) => e.line && e.headsign && !e.cancelled) ?? [],
      all: SightDeparture[] = [
        { line: ride.line, destination: ride.destination, vias: ride.vias },
        ...rows.map((e) => ({
          line: e.line,
          destination: e.headsign,
          vias: e.vias,
        })),
      ];
    const next = s.board(now, all, ride.stopsBefore);
    view = next;
    return (listed = { board: valid, rows, names: next.displays });
  }
  const rules = () => (sight ??= ((ask) => (ask ? openSight(ask) : null))(rulesNow()));
  const shownAs = (e: ArBoardEntry): ArCandidate => ({
    line: e.line,
    destination: e.headsign,
  });
  function otherName({ departures, endsBefore }: SightReading, now: number) {
    if (!departures.length) return display(ride.line, ride.stopsBefore![endsBefore!]);
    const { rows, names } = listed!;
    const near = (d: number[]) => Math.max(...d.map((i) => inView(rows[i - 1], now))),
      kinds = departures.slice().sort((a, b) => near(b) - near(a)),
      displays = kinds.map((d) => names[d[0]]!),
      group = kinds.map((d) => shownAs(rows[d[0] - 1]));
    if (group.length === 1) return nameOf(group[0]);
    const same = new Set(displays.map((n) => n.split('|')[1])).size === 1;
    return nameOf({
      line: [...new Set(group.map((c) => c.line))].join('/'),
      destination: same ? group[0].destination : '',
      group,
    });
  }
  const display = (line: string, dest: string) => `${line} → ${dest}`;
  const nameOf = (c: ArCandidate) =>
    c.group && !c.destination
      ? c.group.map((g) => display(g.line, g.destination)).join(' / ')
      : display(c.line, c.destination);
  function plausibleWhy() {
    const { rows, names } = listed!;
    const runs = rows.filter((_, i) => names[i + 1] === names[0]);
    return !runs.length
      ? 'no_such_run_due'
      : runs.some((e) => e.dep === null || e.pickup === false)
        ? 'a_run_cannot_be_boarded_here'
        : runs.some((e) => e.servesTo === false)
          ? 'a_run_skips_your_stop'
          : runs.some((e) => !(e.servesTo === true || (isRider(e) && e.servesTo == null)))
            ? 'stop_served_unknown'
            : '';
  }
  function labels(now: number): ArLabel[] {
    const fresh = boardFresh(now),
      ownText = display(ride.line, ride.destination);
    if (view.visibleUntil == null || now > view.visibleUntil) return [];
    const out = view.tracks.map((t): ArLabel => {
      const { box, cls } = boxes[t.index];
      const mk = (kind: ArLabelKind, text: string, reason: string): ArLabel => ({
        track: t.id,
        box,
        cls,
        kind,
        text,
        reason,
      });
      if (!t.answer) return mk('none', '', t.reason!);
      if (now > t.until!) return mk('none', '', 'expired');
      if (t.answer.shows === 'wanted')
        return ((why) =>
          why
            ? mk('neutral', `Display: ${ownText}`, why)
            : mk('green', `Your ${ride.mode || 'ride'} ${ownText}`, 'display_matches'))(
          !board ? 'no_board' : !fresh ? 'board_stale' : !board.complete ? 'board_incomplete' : plausibleWhy(),
        );
      const closed = t.answer.shows === 'outOfService',
        reason = closed
          ? 'out_of_service'
          : t.answer.endsBefore != null
            ? 'display_short_turn_before_alighting'
            : 'display_matches_other_departure',
        other = closed ? '' : otherName(t.answer, now),
        text = closed ? 'Not in service' : `Not yours: ${other}`;
      const why = !fresh ? (board ? 'board_stale' : 'no_board') : (t.frames ?? 0) < 2 ? 'one_frame_only' : '';
      // (no departure listed ends there: one picture is too little even to name it)
      const shown = why === 'one_frame_only' && !t.answer.departures.length ? '' : other;
      return !why
        ? mk('red', text, reason)
        : mk(
            shown || closed ? 'neutral' : 'none',
            shown ? `Display: ${other}` : closed ? 'Display: not in service' : '',
            why,
          );
    });
    if (out.filter((l) => l.kind === 'green').length > 1)
      for (const l of out)
        if (l.kind === 'green')
          Object.assign(l, {
            kind: 'neutral',
            text: `Display: ${ownText}`,
            reason: 'multiple_matching_vehicles',
          });
    return out;
  }
  const riderRun = (now: number): ArBoardEntry | null =>
    boardFresh(now) && ride.tripId ? board!.entries.find(isRider) || null : null;
  function banner(now: number): {
    text: string;
    state: 'live' | 'not_on_board' | 'no_live' | 'cancelled' | 'departed';
  } {
    const head = display(ride.line, ride.destination),
      planned = ride.dep ? ` · planned ${swissHm(ride.dep * 1000)}` : '',
      e = boardFresh(now) ? riderRun(now) : undefined;
    if (e === undefined)
      return {
        text: `${head}${planned} · live times unavailable`,
        state: 'no_live',
      };
    if (!e)
      return {
        text: `${head}${planned} · not on the live board`,
        state: 'not_on_board',
      };
    if (e.cancelled) return { text: `${head} · cancelled`, state: 'cancelled' };
    const eta = e.etaS == null ? null : e.etaS - (now - board!.at);
    const quay =
      ride.quayId && e.quayId && e.quayId !== ride.quayId && e.quayLabel ? ` · leaves from ${e.quayLabel} today` : '';
    if (e.state === 'departed' || (eta != null && eta < -90))
      return { text: `${head} · has left${quay}`, state: 'departed' };
    const when =
      e.state === 'at-stop' || (eta != null && eta <= 30)
        ? 'at the stop now'
        : eta != null
          ? `in ${Math.round(eta / 60)} min`
          : '';
    return { text: `${head}${when ? ' · ' + when : ''}${quay}`, state: 'live' };
  }
  function readTarget(now: number): ArBox | 'road' {
    const index = sight?.target(now);
    return index == null ? 'road' : boxes[index].box;
  }
  return {
    detections,
    words,
    labels,
    banner,
    riderRun,
    readTarget,
    boardFailed: (at: number) => note({ at, type: 'board_failed' }),
    board: (b: ArBoard) => {
      note((lastBoardEvent = { at: b.at, type: 'board', board: (board = b) }));
      const s = rules();
      if (s) listing(b.at, s);
    },
    log: () => (lastBoardEvent && !log.includes(lastBoardEvent) ? [lastBoardEvent, ...log] : log.slice()),
    tracks: () => view.tracks.map((t) => ({ id: t.id, ...boxes[t.index], seen: lastDetections })),
    derotation: () => view.gyro,
    /** The shared rules forget what was made ready for it. */
    close: () => {
      sight?.close();
      sight = null;
      listed = null;
      boxes = [];
      view = { visibleUntil: null, tracks: [], gyro: { on: false, better: 0, worse: 0 } };
      lastDetections = -Infinity;
    },
    lastDetections: () => lastDetections,
  };
}
export type ArSession = ReturnType<typeof createArSession>;
/** Keeps the order the page had when a detection held it up: what comes while one is under way waits until its boxes are in. */
export function detectionGate() {
  let under = false;
  const held: (() => void)[] = [],
    after = (f: () => void): void => void (under ? held.push(f) : f());
  return {
    after,
    get under() {
      return under;
    },
    over: () => new Promise<void>((r) => after(r)),
    async run(detect: () => Promise<void>) {
      under = true;
      try {
        await detect();
      } finally {
        under = false;
        held.splice(0).forEach((f) => {
          try {
            f();
          } catch (e) {
            console.error(e);
          }
        });
      }
    },
  };
}
export const boardOf = (d: DueResponse, at: number): ArBoard => ({
  at,
  complete: d.complete === true,
  entries: (d.due || [])
    .filter((x) => x.line && x.headsign)
    .map((x) => ({
      tripId: x.tripId,
      serviceDate: x.serviceDate,
      line: x.line!.name,
      headsign: x.headsign,
      vias: x.vias.length ? x.vias : undefined,
      quayId: x.quayId,
      quayLabel: x.quayLabel,
      state: (wordOf(DueState, x.state) || undefined) as ArBoardEntry['state'],
      etaS: x.etaS,
      dep: x.dep ?? null,
      cancelled: x.cancelled,
      servesTo: x.servesTo,
      pickup: x.pickup,
      live: x.delayS != null,
    })),
});
