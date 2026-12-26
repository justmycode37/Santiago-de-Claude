// The search strip "Where to?". P3 (the new search) goes on from here; until then it opens the search the app has.
import { wrap, inputs } from '../app/search.ts';
import { uncoverSearch, h, kBtn } from '../app/sheet.ts';
import { icon } from './icons.ts';
export function openSearch() {
  uncoverSearch();
  inputs.to.focus();
}
/** With the start's field open as well: another start than where you are. */
export function openSearchFrom() {
  wrap.querySelector<HTMLButtonElement>('#tripBtn')!.click();
}
export function start(host: HTMLElement) {
  host.append(h('div', 'look-strip look-glass',
    kBtn('look-strip-go', null, openSearch, icon('pin', 26), h('span', null, 'Where to?')),
    kBtn('look-strip-from', 'Choose where the trip starts', openSearchFrom, icon('turn', 24))));
}
