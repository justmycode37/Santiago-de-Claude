// "Stations in 3D" of the menu, after the iPhone's StationsScreen.swift: the stations that have levels, by name, with a search. One tapped is shown on the map, with its levels to choose from.
// It needs no map to be there: that comes with the station.
import { LAYERS } from '../../layers.ts';
import { showToast } from '../../toast.ts';
import { icon } from '../../shell/icons.ts';
import { go } from '../../shell/pages.ts';
import { runApp } from '../app-bridge.ts';
import { h, kBtn } from '../ui-bits.ts';
import { matching, type Place } from './matching.ts';
import { stations } from './places.ts';
import { styled } from './style.ts';

let made: { open(): void } | null = null;
function make() {
  const title = Object.assign(h('h2', null, 'Stations in 3D'), { id: 'lookStationsT' }),
    field = Object.assign(h('input', 'look-stations-field'), {
      ...{ type: 'search', placeholder: 'Search for a station', autocomplete: 'off', spellcheck: false },
      enterKeyHint: 'search',
    }),
    rows = h('div', 'look-stations-rows'),
    none = Object.assign(h('p', 'look-stations-none', 'No station of that name'), { hidden: true }),
    card = h(
      'div',
      'look-stations',
      h(
        'div',
        'map-sheet-head',
        title,
        kBtn('map-sheet-x', 'Close', () => layer.close(), h('span', null, icon('close', 18))),
      ),
      h('div', 'look-stations-search', icon('search', 20), field),
      none,
      rows,
    ),
    back = Object.assign(h('div', 'look-stations-back', card), { hidden: true });
  field.setAttribute('aria-label', 'Search for a station');
  none.setAttribute('role', 'status');
  card.tabIndex = -1;
  for (const [k, v] of [
    ['role', 'dialog'],
    ['aria-modal', 'true'],
    ['aria-labelledby', title.id],
  ])
    card.setAttribute(k, v);
  let from: HTMLElement | null = null,
    behind: HTMLElement[] = [],
    all: Place[] = [];
  const layer = LAYERS.kind('look-stations', {
    close: () => {
      back.hidden = true;
      behind.splice(0).forEach((el) => (el.inert = false));
      if (from?.isConnected) from.focus({ preventScroll: true });
    },
  });
  const show = (key: string) => {
    from = null;
    layer.close();
    go('map');
    runApp((a) => a.showStation(key));
  };
  const draw = () => {
    const some = matching(all, field.value);
    none.hidden = !!some.length || !all.length;
    rows.replaceChildren(
      ...some.map(({ key, name }) =>
        kBtn('look-station', null, () => show(key), Object.assign(h('span', null, name), { translate: false })),
      ),
    );
  };
  field.addEventListener('input', draw);
  back.addEventListener('click', (e) => {
    if (e.target === back) layer.close();
  });
  card.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') return (e.stopPropagation(), layer.close());
    if (e.key === 'Enter' && e.target === field) return (rows.firstElementChild as HTMLElement | null)?.click();
    const lines = [...rows.children] as HTMLElement[],
      at = lines.indexOf(document.activeElement as HTMLElement),
      step = { ArrowDown: 1, ArrowUp: -1 }[e.key];
    if (step) {
      e.preventDefault();
      (at + step < 0 ? field : lines[Math.min(lines.length - 1, at + step)])?.focus();
    } else if (e.key === 'Tab') {
      // (what lies behind is not to be reached)
      const own = [...card.querySelectorAll<HTMLElement>('button, input')],
        now = document.activeElement;
      if (e.shiftKey ? now === own[0] || now === card : now === own.at(-1))
        e.preventDefault(), (e.shiftKey ? own.at(-1)! : own[0]).focus();
    }
  });
  document.body.append(back);
  return {
    open() {
      from = document.activeElement as HTMLElement | null;
      field.value = '';
      back.hidden = false;
      // (but for what is said meanwhile)
      behind = ([...document.body.children] as HTMLElement[]).filter(
        (el) => el !== back && !/^(srSay|toast)$/.test(el.id) && el.tagName !== 'SCRIPT' && !el.inert,
      );
      behind.forEach((el) => (el.inert = true));
      layer.open();
      // (on a phone the keyboard would cover the list)
      (matchMedia('(hover: hover)').matches ? field : card).focus({ preventScroll: true });
      stations().then(
        (some) => ((all = some), draw(), (rows.scrollTop = 0)),
        () => (layer.close(), showToast('The stations could not be loaded.')),
      );
    },
  };
}
export async function open() {
  await styled();
  (made ??= make()).open();
}
