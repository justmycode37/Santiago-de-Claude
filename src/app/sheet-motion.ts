// All heights are top edges in viewport coordinates. Only the fully raised
// sheet scrolls. A gesture belongs to either the sheet or the content.
export type Detent = 'low' | 'mid' | 'full';
export type Positions = Record<Detent, number>;

export function snapTo(pos: Positions, current: Detent, y: number, speed: number): Detent {
  const order: Detent[] = pos.mid > pos.full && pos.mid < pos.low ? ['full', 'mid', 'low'] : ['full', 'low'];
  const nearest = order.reduce((a, b) => Math.abs(pos[b] - y) < Math.abs(pos[a] - y) ? b : a);
  // A short flick moves at least one stop. A long drag can skip the middle.
  if (Math.abs(speed) <= .5 || nearest !== current) return nearest;
  return order[order.indexOf(current) + Math.sign(speed)] || nearest;
}

export function moveSheet(el: HTMLElement, offset: number, animate = true) {
  const transform = `translate3d(0px, ${offset}px, 0px)`;
  // A ResizeObserver can run immediately after opening or snapping. Reapplying
  // transition:none even at the same destination cancels the slide.
  if (el.style.transform === transform && !animate) return;
  el.style.transition = animate ? '' : 'none';
  el.style.transform = transform;
}

export function enterSheet(el: HTMLElement, offset: number) {
  moveSheet(el, innerHeight, false);
  void el.offsetHeight;
  moveSheet(el, offset);
}

export function dismissSheet(el: HTMLElement, cleanup: () => void) {
  if (!el.offsetHeight || matchMedia('(prefers-reduced-motion: reduce)').matches) { cleanup(); return; }
  const end = innerHeight - el.getBoundingClientRect().top + 24;
  el.inert = true;
  el.classList.add('sheet-leaving');
  const slide = el.animate([{ translate: '0 0' }, { translate: `0 ${end}px` }], { duration: 220, easing: 'cubic-bezier(.4,0,.7,1)' });
  slide.onfinish = () => {
    if (!el.classList.contains('sheet-leaving')) return;
    restoreSheet(el);
    cleanup();
  };
}
export function restoreSheet(el: HTMLElement) {
  if (!el.classList.contains('sheet-leaving')) return;
  el.classList.remove('sheet-leaving');
  el.inert = false;
  for (const a of el.getAnimations()) a.cancel();
}

interface Sheet {
  el: HTMLElement;
  grip: HTMLElement;
  scroll: () => HTMLElement;
  enabled: () => boolean;
  current: () => Detent;
  positions: () => Positions;
  drag: (y: number) => void;
  settle: (d: Detent) => void;
  hideAt?: () => number;
}

export function bindSheet(s: Sheet) {
  const { el, grip } = s;
  let mode: 'idle' | 'pending' | 'drag' = 'idle';
  let x0 = 0, y0 = 0, top = 0, y = 0, start = 0, hideAt = 0;
  let positions: Positions | undefined;
  let moved = false;
  let samples: { t: number; y: number }[] = [];
  const reset = () => {
    if (mode === 'drag') document.body.classList.remove('sheet-high');
    mode = 'idle';
    positions = undefined;
  };
  function begin(x: number, cy: number) {
    if (!s.enabled()) return;
    moved = false;
    mode = 'pending';
    x0 = x;
    y0 = cy;
    start = performance.now();
  }
  function move(x: number, cy: number, e: TouchEvent | PointerEvent) {
    if (mode === 'idle') return;
    if (!s.enabled()) { reset(); return; }
    const dy = cy - y0;
    if (mode === 'pending') {
      const dx = x - x0;
      if (Math.max(Math.abs(dx), Math.abs(dy)) < 8) return;
      const sc = s.scroll();
      if (Math.abs(dx) > Math.abs(dy) || (s.current() === 'full' && sc.contains(e.target as Node)
        && !grip.contains(e.target as Node) && (sc.scrollTop > 0 || dy < 0))) { reset(); return; }
      mode = 'drag';
      moved = true;
      samples = [{ t: start, y: y0 }];
      // Catch the sheet where the finger meets it, even mid-transition.
      top = el.getBoundingClientRect().top;
      hideAt = s.hideAt?.() ?? 0;
    }
    if (e.cancelable) e.preventDefault();
    const pos = positions ??= s.positions();
    y = top + dy;
    if (y < pos.full) y = pos.full - Math.min(16, Math.sqrt(pos.full - y));
    if (y > pos.low) y = pos.low + Math.min(32, (y - pos.low) * .25);
    s.drag(y);
    if (hideAt) document.body.classList.toggle('sheet-high', y < hideAt);
    const now = performance.now();
    samples.push({ t: now, y: cy });
    while (samples.length > 2 && now - samples[0].t > 110) samples.shift();
  }
  function end(cancel = false) {
    const dragged = mode === 'drag';
    reset();
    if (!dragged || !s.enabled()) return;
    const a = samples[0], b = samples[samples.length - 1];
    const v = !cancel && b.t > a.t && performance.now() - b.t < 100 ? (b.y - a.y) / (b.t - a.t) : 0;
    s.settle(snapTo(s.positions(), s.current(), y, v));
  }
  el.addEventListener('touchstart', e => {
    if (e.touches.length === 1) begin(e.touches[0].clientX, e.touches[0].clientY);
    else end(true);
  }, { passive: true });
  el.addEventListener('touchmove', e => {
    if (e.touches.length === 1) move(e.touches[0].clientX, e.touches[0].clientY, e);
  }, { passive: false });
  el.addEventListener('touchend', () => end());
  el.addEventListener('touchcancel', () => end(true));
  grip.addEventListener('pointerdown', e => {
    if (e.pointerType !== 'mouse' || e.button !== 0 || !s.enabled()) return;
    begin(e.clientX, e.clientY);
    grip.setPointerCapture(e.pointerId);
  });
  grip.addEventListener('pointermove', e => { if (e.pointerType === 'mouse' && grip.hasPointerCapture(e.pointerId)) move(e.clientX, e.clientY, e); });
  grip.addEventListener('lostpointercapture', e => { if (e.pointerType === 'mouse') end(); });
  grip.addEventListener('click', e => {
    if (moved && e.detail) e.stopImmediatePropagation();
    moved = false;
  }, true);

  // Consume the whole wheel burst that raised the sheet, including inertia.
  let lastWheel = -Infinity, snapping = false;
  el.addEventListener('wheel', e => {
    if (!s.enabled() || e.ctrlKey || Math.abs(e.deltaX) >= Math.abs(e.deltaY)) return;
    const now = performance.now(), first = now - lastWheel > 160;
    lastWheel = now;
    if (first) {
      snapping = false;
      if (e.deltaY > 0 && s.current() !== 'full') { s.settle('full'); snapping = true; }
      else if (e.deltaY < 0 && s.scroll().scrollTop <= 0 && s.current() !== 'low') {
        s.settle(s.current() === 'full' ? 'mid' : 'low');
        snapping = true;
      }
    }
    if (snapping) e.preventDefault();
  }, { passive: false });
  return { reset, dragging: () => mode === 'drag', remeasure: () => { positions = undefined; } };
}
