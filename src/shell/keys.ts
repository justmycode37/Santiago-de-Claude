// Keys for the desktop: P3 fills this in (/, arrows, Enter, P, Delete). Here only 1, 2, 3 for the pages and / for the search.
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
