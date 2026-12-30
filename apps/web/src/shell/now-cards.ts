// The cards of the page Now: for Home, Work and the usual routes, when to leave for them from here (NowStore.swift, LeaveCard). One plan a card, only while
// the page is on show, and again when the answer is a minute or two old, when none of it can be reached any more, or when you are somewhere else.
import { KanteJourney, type Journey } from '../engine-journey.ts';
import { KANTE } from '../engine.ts';
import { distM } from '../geo.ts';
import { nowMs } from '../now.ts';
import { rulesNow } from '../rules.ts';
import { SAVED_JOURNEYS, SAVED_PLACES, addFav } from '../saved-places.ts';
import { SEARCH_HISTORY } from '../search-history.ts';
import { SETTINGS } from '../settings.ts';
import { jsonKey } from '../store.ts';
import { swissParts } from '../swiss-time.ts';
import { hideToast, showToast } from '../toast.ts';
import { kDur, lineLabel, modeOf, nounOf } from '../app/line-ui.ts';
import { runApp } from '../app/app-bridge.ts';
import { MODE_NAME, h, kDelay, kSaid } from '../app/ui-bits.ts';
import { icon } from './icons.ts';
import { glide, plain, quoted, steady } from './now-bits.ts';
import { nowIcon } from './now-icons.ts';
import { optionOf } from './now-option.ts';
import { cardShell, type CardShell } from './now-card.ts';
import {
  cardPlan,
  cleanAnswers,
  GRACE_S,
  isDue,
  isWalk,
  knownOf,
  minutesTo,
  otherDay,
  questions,
  shownOf,
  stillGood,
  type Answer,
  type NowOption,
  type NowShown,
  type Place,
} from './now-rules.ts';
import type { Swipes } from './now-swipe.ts';
import {
  NOW_PINS,
  isSame,
  keepingOrder,
  pinList,
  takeAway,
  targets,
  type GonePins,
  type NowTarget,
} from './now-targets.ts';
import { hideWay, showOnMap, showWay } from './now-way.ts';
interface Card {
  target: NowTarget;
  options: NowOption[];
  ways: Journey[];
  asked: number | null;
  from: LngLat | null;
}
export const ANSWERS_KEY = jsonKey<Record<string, Answer>>('now-answers-v1', {
  clean: cleanAnswers,
  default: () => ({}),
  empty: (v) => !Object.keys(v).length,
});
/** "Leave" is a departure's time in the other languages' words of this app; here it is "set off". */
const goWord = () => (/^en\b/.test(document.documentElement.lang || 'en') ? 'Leave' : 'Set off');
export const online = () => navigator.onLine !== false;
/** Whether asking again may help: not where the engine refuses, or is switched off. */
export const passes = (e: unknown) => !['refused', 'off'].includes(KANTE.failure(e) ?? '');
export const secs = () => performance.now() / 1000;
export const clock = (s: number) => swissParts(s * 1000).time;
const nowS = () => nowMs() / 1000,
  hourOf = (ms: number) => swissParts(ms).hour;

/** `wake`: a card had no answer, and `next()` says when it is asked again. */
export function cardsOf(host: HTMLElement, swipes: Swipes, moving: () => Iterable<Element>, wake: () => void) {
  const box = h('div', 'look-cards'),
    made = new Map<string, ReturnType<typeof elementOf>>();
  let cards: Card[] = [],
    here: LngLat | null = null,
    place: Place = { is: 'looking' },
    kept: Record<string, Answer> = {},
    opened = false;
  const plans = questions({ secs, passes }),
    tried = new Map<string, number>();
  let askedWith = '',
    paused = false,
    mine = false,
    undoToast = 0;
  // (with "Remember searches" off they are for this visit only)
  const store = () => (SEARCH_HISTORY.isOn() ? ANSWERS_KEY.set(kept) : ANSWERS_KEY.remove()),
    keep = () => ((kept = stillGood(kept, nowS())), store());
  // On a cold start, wait for the local selector before pruning any stored answers.
  function openAnswers() {
    if (opened || !rulesNow()) return;
    opened = true;
    if (SEARCH_HISTORY.isOn()) kept = stillGood(ANSWERS_KEY.get(), Math.min(nowMs(), Date.now()) / 1000, false);
    store();
  }
  if (!SEARCH_HISTORY.isOn()) ANSWERS_KEY.remove();
  openAnswers();
  /** The history was cleared or switched off: what tells where you go goes with it, and the way back too. */
  function forgetAll() {
    kept = {};
    ANSWERS_KEY.remove();
    hideToast(undoToast);
    tried.clear();
    plans.forget();
    for (const c of cards) Object.assign(c, { options: [], ways: [], asked: null, from: null });
  }
  SEARCH_HISTORY.KEY.onChange(() => {
    if (!mine && !SEARCH_HISTORY.count()) forgetAll();
    if (!mine) changed();
  });
  SETTINGS.onChange((patch) => {
    if ('searchHistory' in patch) patch.searchHistory === false && forgetAll(), changed();
  });
  for (const key of [SAVED_PLACES.KEY, SAVED_JOURNEYS.KEY])
    key.onChange(() => {
      if (!mine) changed();
    });
  const changed = () => (update(), draw(), void refresh());

  /** Which cards there are; what is known of one stays. `inOrder`: the likeliest first, else each keeps its place. */
  function update(inOrder = false) {
    openAnswers();
    if (!opened) return;
    // (where Home was does not stay here once it is taken away in the settings)
    for (const role of ['home', 'work'] as const) if (kept[role] && !SAVED_PLACES.get(role)) delete kept[role], keep();
    const ms = nowMs(),
      trips = SAVED_JOURNEYS.list(ms).filter((s) => s.arr * 1000 > ms),
      wanted = targets({
        pins: pinList(),
        saved: SAVED_PLACES.list(),
        journeys: trips.map(({ j }) => ({ ll: j.to.lngLat, kanteId: j.to.kanteId })),
        history: SEARCH_HISTORY.isOn() ? SEARCH_HISTORY.list() : [],
        here,
        hour: hourOf(ms),
        now: ms,
        hourOf,
      });
    cards = (
      inOrder
        ? wanted
        : keepingOrder(
            cards.map((c) => c.target),
            wanted,
          )
    ).map((target): Card => {
      const { id, to } = target,
        old = cards.find((c) => c.target.id === id),
        { isMoved, ...known } = knownOf(to, old, kept[id]);
      if (isMoved) {
        // (what is still being asked is for the old place)
        hideWay();
        tried.delete(id);
        plans.forget(id);
      }
      return old ? Object.assign(old, { target }, known) : { target, ...known };
    });
  }
  function cancel() {
    paused = true;
    for (const id of plans.cancel()) tried.delete(id);
  }
  /** Asks for the cards that need it, side by side. */
  async function refresh(reconnect = false) {
    const from = here,
      now = nowS();
    if (!from || paused) return;
    const asks = JSON.stringify([KanteJourney.options(), SETTINGS.prefs().lessOutside]),
      other = !!askedWith && askedWith !== asks;
    if (online()) askedWith = asks;
    await Promise.all(
      cards
        .filter((c) =>
          plans.due(
            c.target.id,
            isDue(c.options, {
              asked: c.asked,
              tried: tried.get(c.target.id),
              moved: c.from && distM(from, c.from),
              now,
            }),
            online(),
            reconnect,
            other,
          ),
        )
        .map(async (c) => {
          const { id, to } = c.target;
          tried.set(id, now);
          const got = await plans.ask(
            id,
            (signal) =>
              KanteJourney.plans(
                from,
                { lngLat: to.ll, kanteId: to.kanteId },
                undefined,
                undefined,
                undefined,
                false,
                cardPlan(signal),
              ),
            () => SEARCH_HISTORY.isOn(),
          );
          const card = cards.find((x) => x.target.id === id);
          if (!card) return;
          if (got) {
            const o = got.answer,
              all = [...(o?.list ?? []), ...(o?.walk ? [o.walk] : [])].flatMap((j) => {
                const option = optionOf(j);
                return option ? [{ j, option }] : [];
              });
            Object.assign(card, { options: all.map((x) => x.option), ways: all.map((x) => x.j), asked: now, from });
            if (got.store) {
              kept[id] = {
                options: card.options,
                asked: now,
                from,
                to: { ll: to.ll, ...(to.kanteId && { kanteId: to.kanteId }) },
              };
              keep();
            }
          }
          draw();
          if (!got) wake();
        }),
    );
  }
  const shown = (c: Card, now: number): NowShown =>
    shownOf(c.options, {
      asked: c.asked,
      from: c.from,
      failed: plans.isSaid(c.target.id),
      here,
      place,
      online: online(),
      now,
    });

  update(true);
  // (the history may have been cleared where this page was not there to hear it)
  if (opened && (!SEARCH_HISTORY.isOn() || !SEARCH_HISTORY.count()))
    (kept = Object.fromEntries(Object.entries(kept).filter(([id]) => cards.some((c) => c.target.id === id)))), keep();

  // What a card looks like
  function elementOf(card: Card) {
    const el: { card: Card; drawn: string } & CardShell = {
      card,
      drawn: '',
      ...cardShell(card.target.id, swipes, {
        open: () => open(el.card.target),
        pin: () => pin(el.card.target),
        remove: (swiped) => remove(el.card.target, swiped),
        actions: () => actions(el.card.target),
        atOnce: () => el.card.target.kind === 'route',
      }),
    };
    el.root.addEventListener('pointerenter', (e) => {
      if (e.pointerType === 'mouse') way(el.card);
    });
    el.root.addEventListener('pointerleave', hideWay);
    el.face.addEventListener('focus', () => {
      if (el.face.matches(':focus-visible')) way(el.card);
    });
    el.face.addEventListener('blur', hideWay);
    return el;
  }
  const way = (c: Card) => {
    const s = shown(c, nowS());
    if (s.says === 'option' && c.ways[s.i]) showWay(c.ways[s.i]);
  };
  const titleOf = (t: NowTarget) =>
    t.kind === 'home'
      ? h('strong', null, 'Home')
      : t.kind === 'work'
        ? h('strong', null, 'Work')
        : plain(h('strong', null, t.to.title));
  const NOTE = { old: 'As of', offline: 'No internet · as of', failed: 'Not updated · as of' };
  function details(s: NowShown): Node[] {
    const line = (...kids: Parameters<typeof h>[2][]) => h('small', null, ...kids);
    if (s.says === 'noWay') return [line('No connection found right now')];
    if (s.says === 'offline') return [line('No internet connection')];
    if (s.says === 'failed') return [line('Connections could not be loaded')];
    if (s.says !== 'option') return []; // (the page says it once, not each card)
    const { option: o, note } = s,
      label = o.line && lineLabel(o.line),
      noun = o.line && nounOf(modeOf(o.line.category)),
      out: Node[] = [];
    // (a number alone says too little: "Bus 107"; "IC 1" says it all)
    if (o.line)
      out.push(
        line(
          /^\d/.test(label!) && [h('span', null, MODE_NAME[modeOf(o.line.category)]), ' '],
          plain(h('span', null, label)),
          o.quay &&
            !o.quay.planned && [
              '\u00A0· ',
              h('span', 'now-keep', h('span', null, noun), ' ', plain(h('span', null, o.quay.label))),
            ],
          !!o.late && [' ', kDelay(o.late)],
        ),
      );
    if (o.quay?.planned)
      out.push(
        h(
          'small',
          'now-alert',
          nowIcon('warning', 16),
          h(
            'span',
            null,
            h('span', null, noun),
            ' ',
            plain(h('span', null, o.quay.label)),
            ', ',
            h('span', 'now-keep', h('span', null, 'not'), ' ', plain(h('span', null, o.quay.planned))),
          ),
        ),
      );
    out.push(
      line(
        h('span', 'now-keep', `there ${clock(o.arrive)}`),
        o.changes > 0 && ['\u00A0· ', h('span', 'now-keep', o.changes === 1 ? '1 change' : `${o.changes} changes`)],
      ),
    );
    if (note) out.push(h('small', 'now-note', `${NOTE[note.why]} ${clock(note.asked)}`));
    return out;
  }
  /** "Leave in" and, large, how soon: the one thing the page is opened for. A walk: how long it takes. */
  function when(s: NowShown, now: number) {
    if (s.says === 'searching') return h('span', 'now-busy', kSaid('Searching…'));
    if (s.says !== 'option') return null;
    const o = s.option,
      min = isWalk(o) ? Math.max(1, Math.ceil((o.arrive - o.leave) / 60)) : minutesTo(o.leave, now),
      day = min == null && otherDay(o.leave, now);
    return h(
      'span',
      'look-when',
      h('small', null, isWalk(o) ? 'On foot' : min == null ? 'Leave at' : min ? 'Leave in' : goWord()),
      h('b', null, min == null ? clock(o.leave) : !min ? 'Now' : min < 60 ? `${min} min` : kDur(min * 60)),
      day && h('span', 'now-day', day),
    );
  }
  function paint(el: ReturnType<typeof elementOf>, now: number) {
    const { target: t } = el.card,
      s = shown(el.card, now),
      key = JSON.stringify([
        t.to.title,
        t.kind,
        t.pinned,
        s,
        s.says === 'option' && [minutesTo(s.option.leave, now), otherDay(s.option.leave, now)],
        document.documentElement.lang,
      ]);
    if (el.drawn === key) return;
    el.drawn = key;
    el.root.classList.toggle('dim', s.says === 'option' && s.dim);
    const name = h('span', 'now-name', titleOf(t), t.pinned && [' ', nowIcon('pinned', 16), kSaid('Pinned')]);
    el.face.replaceChildren(
      h('span', 'now-sign', nowIcon(t.kind === 'home' ? 'house' : t.kind, 30)),
      h('span', 'look-card-text', name, ...details(s)),
      ...[when(s, now)].filter((x) => !!x),
    );
    el.sign(t.pinned);
  }
  function draw() {
    const now = nowS(),
      was = [...box.children],
      next = cards.map((c) => {
        const el = made.get(c.target.id) ?? made.set(c.target.id, elementOf(c)).get(c.target.id)!;
        return Object.assign(el, { card: c });
      });
    for (const [id, el] of made) if (!next.includes(el)) swipes.open === el.swipe && swipes.close(), made.delete(id);
    steady(
      host,
      () => host.querySelectorAll('.now-card, .now-row-in, .look-stop, .look-dep'),
      () => {
        next.forEach((el) => paint(el, now));
        if (was.length !== next.length || next.some((el, i) => el.root !== was[i])) {
          const at = document.activeElement as HTMLElement | null;
          next.forEach(({ root }, i) => {
            if (box.children[i] !== root) box.insertBefore(root, box.children[i] ?? null);
          });
          while (box.children.length > next.length) box.lastElementChild!.remove();
          if (at && at !== document.activeElement && box.contains(at)) at.focus({ preventScroll: true });
        }
      },
    );
  }

  // What is done with a card
  function open({ to }: NowTarget) {
    hideWay();
    runApp((a) => {
      if (!a.startHere()) return;
      a.showDestinationJourney({
        title: to.title,
        subtitle: to.sub,
        lngLat: to.ll,
        kanteId: to.kanteId,
        origin: to.origin,
      });
    });
  }
  const moved = (change: () => void) => (
    glide(moving, () => {
      change();
      draw();
    }),
    void refresh()
  );
  const byMyself = <T>(run: () => T): T => {
    mine = true;
    try {
      return run();
    } finally {
      mine = false;
    }
  };
  function cameBack(gone: GonePins) {
    if (gone.length) NOW_PINS.restore(gone);
    moved(() => update(true));
  }
  function pin(t: NowTarget) {
    if (!t.pinned)
      return (
        moved(() => {
          NOW_PINS.add(t);
          update();
        }),
        host.scrollTo({ top: 0, behavior: 'smooth' })
      );
    let gone: GonePins = [];
    moved(() => {
      gone = NOW_PINS.remove(t);
      update(true);
    });
    // (nothing but the pin kept it here: that is said, with a way back)
    if (!cards.some((c) => isSame(c.target.to, t.to)))
      undoToast = showToast(
        [t.kind === 'home' ? 'Home' : t.kind === 'work' ? 'Work' : quoted(t.to.title), 'is no longer pinned'],
        7000,
        { label: 'Undo', run: () => cameBack(gone) },
      );
  }
  function remove(t: NowTarget, swiped = false) {
    const el = made.get(t.id),
      focus = !swiped && !!el?.root.contains(document.activeElement),
      at = cards.findIndex((c) => c.target.id === t.id);
    const go = () => {
      let gone: GonePins = [],
        back = () => true;
      hideWay();
      moved(() => {
        [back, gone] = byMyself(() => [takeAway(t), NOW_PINS.remove(t)]);
        delete kept[t.id];
        tried.delete(t.id);
        plans.forget(t.id);
        made.delete(t.id);
        cards = cards.filter((c) => c.target.id !== t.id);
        keep();
        update();
      });
      if (focus)
        (
          box.children[Math.min(at, box.children.length - 1)]?.querySelector<HTMLElement>('.now-face') ??
          host.querySelector<HTMLElement>('button')
        )?.focus({ preventScroll: true });
      undoToast = showToast([quoted(t.to.title), 'removed'], 7000, {
        label: 'Undo',
        run: () => {
          const ok = byMyself(back);
          cameBack(gone);
          if (!ok) showToast('Could not change your saved places on this device.');
        },
      });
    };
    swiped && el?.swipe ? el.swipe.leave(go) : go();
  }
  const actions = (t: NowTarget) => [
    { label: t.pinned ? 'Unpin' : 'Pin', sign: nowIcon(t.pinned ? 'unpin' : 'pinned', 20), run: () => pin(t) },
    { label: 'Show on map', sign: icon('map', 20), run: () => showOnMap(t.to) },
    t.kind === 'route'
      ? {
          label: 'Save',
          sign: icon('star', 20),
          run: () => {
            if (addFav(t.to)) showToast([quoted(t.to.title), 'saved']);
          },
        }
      : {
          label: 'Change',
          sign: nowIcon('pencil', 20),
          run: () => runApp((a) => a.setRole(t.kind as 'home' | 'work')),
        },
    { label: 'Remove', sign: nowIcon('bin', 20), run: () => remove(t), alert: true },
  ];
  return {
    box,
    update,
    refresh,
    draw,
    cancel,
    close: () => {
      cancel();
      swipes.close();
      hideWay();
    },
    count: () => cards.length,
    /** `here`: known well enough to say when to leave. */
    look(at: LngLat | null, where: Place) {
      paused = false;
      place = where;
      if (!(at && here && distM(at, here) < 10)) here = at;
    },
    /** Seconds until a card that had no answer is asked again. */
    next: () => (here && online() ? plans.next(cards.map((c) => c.target.id)) : Infinity),
    /** When a connection can be reached no more: another one takes its place. */
    goes: () =>
      cards
        .flatMap((c) => c.options)
        .filter((o) => !isWalk(o))
        .map((o) => o.leave + GRACE_S),
  };
}
