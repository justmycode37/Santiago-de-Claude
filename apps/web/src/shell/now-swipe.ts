// A finger that moves a card of the page Now across: to its start the bin, to its end the pin (SwipeRules.swift, CardSwipe.swift).
/** So wide is the bin that stays, and so far it is to the pin. */
export const BUTTON = 84;
/** So near the edge of the window a swipe is the browser's, for Back and Forward. */
export const EDGE = 24;
export type Rest = 'closed' | 'open' | 'deleted' | 'pinned';
const heavy = (x: number, free: number) => (x <= free ? x : free + (x - free) * 0.2);
/** `atOnce`: a long swipe deletes it. (Home and Work are saved addresses: they go only with a tap on the bin.) All ways are along the reading direction. */
export const swipeRules = (width: number, atOnce: boolean) => {
  const long = Math.max(width * 0.55, BUTTON * 1.6),
    share = (x: number) => (x > 0 ? x / BUTTON : atOnce ? -x / long : 0);
  return {
    long,
    share,
    /** Where the card is, `moved` from where it was. An open one closes first, before the pin can be reached. */
    at(start: number, moved: number) {
      const x = start + moved;
      if (x >= 0) return start < 0 ? 0 : heavy(x, BUTTON + 20);
      return atOnce ? Math.max(x, -width) : -heavy(-x, BUTTON + 8);
    },
    /** What comes of it as the finger lets go, by where it would come to rest: a flick is enough, and one back takes it back. `speed`: px/s */
    rest(x: number, speed: number, past = false): Rest {
      const end = x + speed * 0.1;
      if (x * end > 0 && share(end) >= (past ? 0.96 : 1)) return x > 0 ? 'pinned' : 'deleted';
      return x < 0 && x + speed * 0.18 < -BUTTON / 2 ? 'open' : 'closed';
    },
  };
};
/** Whether a movement that begins is the card's: clearly across, and not one from the window's edge inwards. */
export function swipeBegins(
  dx: number,
  dy: number,
  { from, width, open }: { from: number; width: number; open: boolean },
): boolean {
  if (Math.abs(dx) <= Math.abs(dy) * 1.4) return false;
  return open || (dx > 0 ? from > EDGE : width - from > EDGE);
}
export interface Swipe {
  close(): void;
  leave(done: () => void): void;
}
export type Swipes = ReturnType<typeof swipesOf>;
/** One card open at a time; scrolling, or a tap elsewhere, closes it. */
export function swipesOf(host: HTMLElement) {
  let open: Swipe | null = null,
    scrolledAt = 0;
  const S = {
    get open() {
      return open;
    },
    close(but: Swipe | null = null) {
      if (open && open !== but) ((s) => ((open = null), s.close()))(open);
    },
    bind(
      card: HTMLElement,
      face: HTMLElement,
      { atOnce, end }: { atOnce: () => boolean; end: (rest: 'deleted' | 'pinned') => void },
    ): Swipe {
      const still = () => matchMedia('(prefers-reduced-motion: reduce)').matches,
        way = () => (getComputedStyle(card).direction === 'rtl' ? -1 : 1);
      let x = 0,
        start = 0,
        id = -1,
        from = { x: 0, y: 0, screen: 0 },
        on = false,
        moved = false,
        past = false,
        leaving = false,
        points: { x: number; t: number }[] = [],
        timer = 0;
      const put = (to: number) => {
        x = to;
        card.classList.toggle('bin', x < 0);
        if (x > 0) card.classList.add('to-pin');
        face.style.transform = x ? `translateX(${x * way()}px)` : '';
        card.style.setProperty('--x', `${Math.abs(x)}px`);
      };
      const swipe: Swipe = {
        close() {
          settle(false);
        },
        leave(done) {
          leaving = true;
          S.close(swipe);
          if (open === swipe) open = null;
          if (still()) return done();
          card.classList.add('settles', 'past');
          put(-card.offsetWidth);
          setTimeout(done, 230);
        },
      };
      function settle(toOpen: boolean) {
        if (leaving) return;
        const wasPin = x > 0;
        card.classList.add('settles');
        card.classList.remove('past');
        put(toOpen ? -BUTTON : 0);
        if (!toOpen) card.classList.toggle('bin', !wasPin); // (its ground stays behind it until it is back)
        card.classList.toggle('open', toOpen);
        if (toOpen) S.close(swipe), (open = swipe);
        else if (open === swipe) open = null;
        clearTimeout(timer);
        timer = window.setTimeout(() => {
          if (!x && !on) card.classList.remove('settles', 'bin', 'to-pin');
        }, 320);
      }
      const rules = () => swipeRules(card.offsetWidth, atOnce());
      card.addEventListener('pointerdown', (e) => {
        if (id < 0) moved = false;
        if (e.pointerType === 'mouse' || leaving || id >= 0) return;
        [id, on, moved] = [e.pointerId, false, performance.now() - scrolledAt < 80];
        from = { x: e.clientX, y: e.clientY, screen: e.clientX };
      });
      card.addEventListener('pointermove', (e) => {
        if (e.pointerId !== id || leaving) return;
        const dx = e.clientX - from.x,
          dy = e.clientY - from.y;
        if (!on) {
          if (Math.hypot(dx, dy) < 8) return;
          moved = true;
          if (!swipeBegins(dx, dy, { from: from.screen, width: innerWidth, open: x !== 0 })) return void (id = -1);
          // (from where it is now: the card does not jump to the finger)
          [on, start, from, points, past] = [true, x, { ...from, x: e.clientX }, [], false];
          clearTimeout(timer);
          card.classList.remove('settles');
          card.setPointerCapture(e.pointerId);
          S.close(swipe);
        }
        const r = rules();
        points = [...points.filter((p) => e.timeStamp - p.t < 90), { x: e.clientX, t: e.timeStamp }];
        put(r.at(start, (e.clientX - from.x) * way()));
        past = r.share(x) >= (past ? 0.96 : 1);
        card.classList.toggle('past', past);
      });
      const lift = (e: PointerEvent, gone: boolean) => {
        if (e.pointerId !== id) return;
        id = -1;
        if (!on) return;
        on = false;
        const a = points[0],
          speed =
            a && e.timeStamp - a.t > 8 && e.timeStamp - points.at(-1)!.t < 60
              ? ((e.clientX - a.x) / (e.timeStamp - a.t)) * 1000 * way()
              : 0;
        const rest = gone ? 'closed' : rules().rest(x, speed, past);
        if (rest === 'closed' || rest === 'open') return settle(rest === 'open');
        if (rest === 'pinned') settle(false);
        end(rest);
      };
      card.addEventListener('pointerup', (e) => lift(e, false));
      card.addEventListener('pointercancel', (e) => lift(e, true));
      // (a finger that scrolled or moved a card has tapped nothing; and with one open the first tap on a card only closes it)
      face.addEventListener(
        'click',
        (e) => {
          const drop = moved || !!open;
          moved = false;
          if (drop && e.detail) e.preventDefault(), e.stopImmediatePropagation(), S.close();
        },
        true,
      );
      return swipe;
    },
  };
  let top = 0;
  host.addEventListener(
    'scroll',
    () => {
      if (Math.abs(host.scrollTop - top) > 3) scrolledAt = performance.now();
      if (open && Math.abs(host.scrollTop - top) > 6) S.close();
      if (!open) top = host.scrollTop;
    },
    { passive: true },
  );
  addEventListener(
    'pointerdown',
    (e) => {
      top = host.scrollTop;
      if (open && !(e.target as Element).closest?.('.now-card')) S.close();
    },
    true,
  );
  return S;
}
