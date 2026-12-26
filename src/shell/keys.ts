// Keys for the desktop: 1, 2, 3 for the pages and / for the search. On a card of Now, P pins it and Delete or Backspace removes it (now-cards.ts).
// The search's own (arrows, Enter) come here with the new search (P3).
import { openSearch } from './strip.ts';
import { PAGES, currentSize, go } from './pages.ts';
const typing = (el: Element | null) => !!el?.closest('input, textarea, select, [contenteditable]');
export function start() {
  addEventListener('keydown', (e) => {
    if (currentSize() !== 'desktop' || e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey || typing(document.activeElement)
      || document.querySelector('[aria-modal="true"]:not([hidden], [inert], [aria-hidden="true"])')) return;
    const page = PAGES[Number(e.key) - 1];
    if (page) go(page);
    else if (e.key === '/') (e.preventDefault(), openSearch());
  });
}
