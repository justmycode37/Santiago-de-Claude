// Tracks the bottom edge of top-anchored UI cards into --top-ui (without the map).
import { root } from '../theme.ts';

let lastTopUi = -1;
const has = (c: string) => document.body.classList.contains(c);

export function topUiBottom() {
  if (has('home-open') && !has('searching') && !has('plan-open')) return 0;
  const wrap = document.getElementById('searchWrap'),
    form = document.getElementById('searchForm'),
    jPillEl = document.getElementById('jPill');
  const bot = (el: HTMLElement | null, off = 0) => (el?.offsetHeight ? off + el.offsetTop + el.offsetHeight : 0);
  return Math.max(
    bot(form, wrap?.offsetTop ?? 0),
    bot(jPillEl),
    bot(has('vehicle-following') && !has('following') ? document.querySelector<HTMLElement>('.follow-card') : null),
  );
}

export const layoutTop = () => {
  const px = topUiBottom();
  if (px !== lastTopUi) {
    lastTopUi = px;
    root.style.setProperty('--top-ui', `${px}px`);
  }
};
