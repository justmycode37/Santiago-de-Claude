// The search strip "Where to?" at the foot of the pages, and what it opens: the search (search-page.ts) and the timetable (search-trip.ts), with search13.css.
import { wrap } from '../app/search.ts';
import { uncoverSearch, h, kBtn } from '../app/sheet.ts';
import { openField } from '../app/trip-ends.ts';
import { LAYERS } from '../layers.ts';
import { icon } from './icons.ts';
import * as page from './search-page.ts';
import * as timetable from './search-trip.ts';
export function openSearch() {
  page.openedFrom(document.activeElement);
  uncoverSearch();
  openField('to');
}
/** The timetable with nothing in it yet: another start than where you are, or a time first. */
export function openSearchFrom() {
  if (document.body.matches('.plan-open, .following')) return openSearch(); // (the button would swap that trip's ends)
  wrap.querySelector<HTMLButtonElement>('#tripBtn')!.click();
}
export function start(host: HTMLElement) {
  document.head.append(Object.assign(document.createElement('link'), { rel: 'stylesheet', href: 'search13.css' }));
  wrap.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !e.isComposing) (e.preventDefault(), LAYERS.of('search').close()); });
  host.append(h('div', 'look-strip look-glass',
    kBtn('look-strip-go', null, openSearch, icon('pin', 26), h('span', null, 'Where to?')),
    kBtn('look-strip-from', 'Choose where the trip starts', openSearchFrom, icon('turn', 24))));
  page.start(openSearchFrom);
  timetable.start(host);
}
