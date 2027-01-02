// The journeys you saved, as cards of the page Now (docs/look-13.md): each its own rides and times, not the place it goes to. Tapped, that very journey opens; pinned,
// it stands on top; removed, it is a saved journey no more. Each asks for its live times in one question, seldom while it is long until then.
import { nowMs } from '../now.ts';
import { SAVED_JOURNEYS, sameSave, type SavedJourney } from '../saved-places.ts';
import { viasOf } from '../shared-journey.ts';
import { storedList } from '../store.ts';
import { showToast } from '../toast.ts';
import { runApp } from '../app/app-bridge.ts';
import { kDur, modeOf, nounOf } from '../app/line-ui.ts';
import { MODE_NAME, h, kDelay, kSaid } from '../app/ui-bits.ts';
import { placeNames } from '../app/via-host.ts';
import { glide, plain, quietRow, quoted, steady } from './now-bits.ts';
import { cardShell } from './now-card.ts';
import { clock, online, passes, secs } from './now-cards.ts';
import { nowIcon } from './now-icons.ts';
import { questions } from './now-rules.ts';
import { goesOf, isDue, isOld, placed, restOf, whenOf, type SavedCard, type SavedRide } from './saved-card.ts';
import { savedTimes } from './saved-times.ts';
import type { Swipes } from './now-swipe.ts';
/** The pinned ones, by their id: kept apart from the pinned places, which go by what is there. */
export const JOURNEY_PINS_KEY = storedList('now-journey-pins-v1', (v) =>
  ((id) => (typeof id === 'string' && id && id.length <= 40 ? { id } : null))((v as { id?: unknown } | null)?.id),
);
const nowS = () => nowMs() / 1000,
  say = 'Could not change your saved journeys on this device.';

/** `moving`: what glides as a card comes or goes; `wake`: a card had no answer, or another one is on show. */
export function savedOf(host: HTMLElement, swipes: Swipes, moving: () => Iterable<Element>, wake: () => void) {
  const above = h('div', 'look-cards now-saved'),
    below = h('div', 'look-cards now-saved'),
    more = h('div', 'now-more'),
    made = new Map<string, ReturnType<typeof elementOf>>();
  const times = new Map<string, ReturnType<typeof savedTimes>>(),
    asks = questions({ secs, passes, kind: 'saved' });
  let shown: SavedCard[] = [],
    all = false;
  const isPinned = (id: string) => JOURNEY_PINS_KEY.get().some((p) => p.id === id);
  const setPins = (ids: string[]) => JOURNEY_PINS_KEY.set(ids.map((id) => ({ id })));
  function cardsNow(now: number): SavedCard[] {
    const saved = SAVED_JOURNEYS.list(now * 1000);
    for (const [id, t] of times)
      if (!saved.some((s) => sameSave(s, t.saved))) {
        times.delete(id);
        asks.forget(id);
      }
    return saved.map((s) => {
      let t = times.get(s.id);
      if (!t) {
        times.set(s.id, (t = savedTimes(s)));
        t.opened?.then(
          () => (draw(), refresh()),
          () => {},
        );
      }
      return { s, says: t.says(now), pinned: isPinned(s.id) };
    });
  }

  // After the short retries, wait the normal interval from the last attempt. Keep the live timestamps intact.
  const timing = (t: ReturnType<typeof savedTimes>) => ({
    asked: asks.isFailing(t.saved.id) ? t.tried : t.asked,
    tried: t.tried,
  });
  async function refresh(reconnect = false) {
    const now = nowS();
    await Promise.all(
      shown.map(async ({ s, says }) => {
        const t = times.get(s.id);
        if (!t?.available || says.is === 'there' || !asks.due(s.id, isDue(says, timing(t), now), online(), reconnect))
          return;
        const current = () => times.get(s.id) === t && sameSave(t.saved, find(s.id));
        const got = await asks.ask(s.id, (signal) => t.refresh(now, () => !signal.aborted && current(), signal));
        if (!current()) return;
        draw();
        if (!got || (t.available && t.asked == null)) wake();
      }),
    );
  }

  function elementOf(card: SavedCard) {
    const { id } = card.s,
      does = {
        open: () => open(id),
        pin: () => pin(id),
        remove: (swiped: boolean) => remove(id, swiped),
        actions: () => actions(id),
        atOnce: () => true,
      };
    return { card, drawn: '', ...cardShell(`journey:${id}`, swipes, does) };
  }
  const name = (title: string) =>
    title === 'Your location' || title === 'Map centre' ? h('span', null, title) : plain(h('span', null, title));
  const namesOf = (s: SavedJourney) => placeNames([s.j.from, ...viasOf(s.j.via), s.j.to]);
  /** "Bern → Zürich HB": on two lines the arrow stands with the second name. What is between them stands with the times. */
  const titleOf = (s: SavedJourney) => {
    const all = namesOf(s);
    return h(
      'strong',
      null,
      name(all[0]),
      all.length > 1 && [' ', h('span', 'now-way', '→ ', name(all[all.length - 1]))],
    );
  };
  const line = (...kids: Parameters<typeof h>[2][]) => h('small', null, ...kids);
  // (a number alone says too little: "Bus 107"; "IC 1" says it all)
  const label = (r: SavedRide) => [
    /^\d/.test(r.label) && r.category && [h('span', null, MODE_NAME[modeOf(r.category)]), ' '],
    plain(h('span', null, r.label)),
  ];
  function noteOf({ s, says }: SavedCard, now: number) {
    const at = times.get(s.id)?.heard ?? null;
    if (at == null)
      return says.is === 'ahead' && says.leave - now < 3600 && asks.isSaid(s.id) ? 'Live times unavailable' : null;
    if (!isOld(says, at, now)) return null;
    return `${!online() ? 'No internet · as of' : asks.isSaid(s.id) ? 'Not updated · as of' : 'As of'} ${clock(at)}`;
  }
  function details({ s, says: v }: SavedCard, note: string | null): Node[] {
    const first = v.rides[0],
      noun = nounOf(modeOf(first?.category ?? '')),
      vias = namesOf(s).slice(1, -1),
      out: Node[] = [
        line(
          plain(h('span', 'now-keep', `${clock(v.leave)} – ${clock(v.arrive)}`)),
          vias.length > 0 && [
            '\u00A0· ',
            vias.flatMap((t, i) => [i > 0 && ', ', h('span', 'now-way', !i && [h('span', null, 'via'), ' '], name(t))]),
          ],
        ),
      ];
    if (first)
      out.push(
        line(
          v.rides.flatMap((r, i) => [i > 0 && ' → ', h('span', 'now-keep', label(r))]),
          v.is === 'ahead' &&
            first.quay &&
            !first.planned && [
              '\u00A0· ',
              h('span', 'now-keep', h('span', null, noun), ' ', plain(h('span', null, first.quay))),
            ],
          !!first.late && v.is !== 'there' && [' ', kDelay(first.late)],
        ),
      );
    else if (s.j.description) out.push(line(plain(h('span', null, s.j.description))));
    if (v.is === 'ahead' && first?.planned && first.quay)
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
            plain(h('span', null, first.quay!)),
            ', ',
            h('span', 'now-keep', h('span', null, 'not'), ' ', plain(h('span', null, first.planned))),
          ),
        ),
      );
    if (v.off)
      out.push(
        h(
          'small',
          'now-alert',
          nowIcon('warning', 16),
          h(
            'span',
            null,
            v.off.why === 'missed'
              ? [h('span', null, 'Not enough time to change at'), ' ', plain(h('span', null, v.off.ride.from))]
              : [
                  label(v.off.ride),
                  ' ',
                  v.off.why === 'cancelled'
                    ? h('span', null, 'is cancelled')
                    : [h('span', null, 'no longer stops at'), ' ', plain(h('span', null, v.off.ride[v.off.why]))],
                ],
          ),
        ),
      );
    else if (v.tight) out.push(h('small', 'now-alert', nowIcon('warning', 16), h('span', null, 'Tight connection')));
    if (note) out.push(h('small', 'now-note', note));
    return out;
  }
  function paint(el: ReturnType<typeof elementOf>, now: number) {
    const { s, says, pinned } = el.card,
      w = whenOf(says, now),
      note = noteOf(el.card, now),
      key = JSON.stringify([s.j.description, says, pinned, w, note]);
    if (el.drawn === key) return;
    el.drawn = key;
    el.face.replaceChildren(
      h('span', 'now-sign', nowIcon('saved', 30)),
      h(
        'span',
        'look-card-text',
        h('span', 'now-name', titleOf(s), pinned && [' ', nowIcon('pinned', 16), kSaid('Pinned')]),
        ...details(el.card, note),
      ),
      h(
        'span',
        'look-when',
        h('small', null, w.min === 0 ? (says.walk ? 'Set off' : 'Leaves') : w.word),
        h('b', null, w.min == null ? clock(w.at!) : !w.min ? 'Now' : w.min < 60 ? `${w.min} min` : kDur(w.min * 60)),
        w.day && h('span', 'now-day', w.day),
      ),
    );
    el.sign(pinned);
  }
  function fill(box: HTMLElement, cards: SavedCard[]) {
    cards.forEach((c, i) => {
      const { root } = made.get(c.s.id)!;
      if (box.children[i] !== root) box.insertBefore(root, box.children[i] ?? null);
    });
    while (box.children.length > cards.length) box.lastElementChild!.remove();
  }
  function draw() {
    const now = nowS(),
      all_ = cardsNow(now),
      at = placed(all_, now, all),
      cards = [...at.above, ...at.below],
      isNew = cards.some((c) => !shown.some((o) => sameSave(c.s, o.s))),
      focus = document.activeElement as HTMLElement | null;
    shown = cards;
    for (const c of cards) (made.get(c.s.id) ?? made.set(c.s.id, elementOf(c)).get(c.s.id)!).card = c;
    for (const [id, el] of made)
      if (!cards.some((c) => c.s.id === id)) swipes.open === el.swipe && swipes.close(), made.delete(id);
    steady(
      host,
      () => host.querySelectorAll('.now-card, .now-row-in, .look-stop, .look-dep'),
      () => {
        for (const c of cards) paint(made.get(c.s.id)!, now);
        // (one that goes from below to above is taken out there first)
        fill(above, at.above);
        fill(below, at.below);
        const row = at.more || (all && placed(all_, now).more) ? (at.more ? 'Show all' : 'Show fewer') : '';
        if (more.dataset.says !== row)
          (more.dataset.says = row),
            more.replaceChildren(
              ...(row
                ? [
                    quietRow(nowIcon('saved', 28.5), 'Saved journeys', row, () =>
                      glide(moving, () => {
                        all = !all;
                        draw();
                        wake();
                      }),
                    ),
                  ]
                : []),
            );
      },
    );
    if (focus && focus !== document.activeElement && (above.contains(focus) || below.contains(focus)))
      focus.focus({ preventScroll: true });
    if (isNew) wake();
  }

  // What is done with a card
  const find = (id: string) => SAVED_JOURNEYS.list(nowMs()).find((s) => s.id === id);
  const change = (what: () => void) => {
    glide(moving, () => {
      what();
      draw();
    });
    wake();
  };
  function open(id: string) {
    const s = find(id);
    s ? runApp((a) => a.openSaved(s.j)) : draw();
  }
  function pin(id: string) {
    const was = isPinned(id),
      ids = JOURNEY_PINS_KEY.get()
        .map((p) => p.id)
        .filter((p) => p !== id && find(p));
    change(() => setPins(was ? ids : [id, ...ids]));
    if (!was) host.scrollTo({ top: 0, behavior: 'smooth' });
  }
  function remove(id: string, swiped = false) {
    const el = made.get(id),
      s = find(id),
      focus = !swiped && !!el?.root.contains(document.activeElement);
    if (!s) return draw();
    const go = () => {
      const pinned = isPinned(id);
      let ok = false;
      change(() => {
        ok = SAVED_JOURNEYS.remove(id, nowMs());
        if (ok)
          made.delete(id),
            setPins(
              JOURNEY_PINS_KEY.get()
                .map((p) => p.id)
                .filter((p) => p !== id),
            );
      });
      if (!ok) return void (el?.swipe.close(), showToast(say));
      if (focus)
        (host.querySelector<HTMLElement>('.now-face') ?? host.querySelector<HTMLElement>('button'))?.focus({
          preventScroll: true,
        });
      showToast([quoted(namesOf(s).join(' → ')), 'removed'], 7000, {
        label: 'Undo',
        run: () => {
          let back = false;
          change(() => {
            back = SAVED_JOURNEYS.restore(s, nowMs());
            if (back && pinned) setPins([id, ...JOURNEY_PINS_KEY.get().map((p) => p.id)]);
          });
          if (!back) showToast(say);
        },
      });
    };
    swiped && el ? el.swipe.leave(go) : go();
  }
  const actions = (id: string) => [
    { label: isPinned(id) ? 'Unpin' : 'Pin', sign: nowIcon(isPinned(id) ? 'unpin' : 'pinned', 20), run: () => pin(id) },
    { label: 'Remove', sign: nowIcon('bin', 20), run: () => remove(id), alert: true },
  ];
  return {
    above,
    below,
    more,
    draw,
    refresh,
    close: () => {
      for (const id of asks.cancel()) {
        const card = times.get(id);
        if (card) card.tried = null;
      }
    },
    KEY: SAVED_JOURNEYS.KEY,
    /** Seconds until one of them is asked again. */
    next: () => {
      if (!online()) return Infinity;
      const active = shown.filter(({ s, says }) => says.is !== 'there' && times.get(s.id)?.available);
      return Math.min(
        asks.next(active.map((c) => c.s.id)),
        ...active.map(({ s, says }) => {
          const { asked } = timing(times.get(s.id)!);
          return asked == null ? 0 : Math.max(20, restOf(says, nowS()) - (nowS() - asked));
        }),
      );
    },
    goes: () => shown.flatMap((c) => goesOf(c.says)),
  };
}
