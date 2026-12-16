// ---- "More ways to buy": the sheet that lists the ways to buy a ticket for the journey on show (SBB's page for this
//      exact connection first, then the regional network's, FAIRTIQ, EasyRide), and what the traveller's passes say of
//      it. The choices and what to say are ticket-options.ts; journey-actions.ts builds them from the journey. A modal
//      <dialog> (the browser traps the focus and Esc closes it), a layer of the Back stack over the trip. docs/journeys.md ----
import { h, kIcon, kSaid } from './sheet.ts';
import { LAYERS } from '../layers.ts';
import type { Coverage, TicketOption } from '../ticket-options.ts';

let current: HTMLDialogElement | null = null;
/** Back closes it as its ✕ does (src/layers.ts). Not `within` the trip: a dialog in the page's top layer does not go
 *  with the trip's sheet, so when the trip closes under it (Back past it, #settings typed in the address) its close
 *  runs too, as the fares add-on's dialog's does. endJourney() and a new journey on show close it as well. */
const layer = LAYERS.kind('tickets', { close: () => current?.close() });

/** What the sheet shows: the options (the SBB one first) and what the traveller's passes say. `trigger` gets the focus back. */
export interface ChooserArgs { options: TicketOption[]; coverage: Coverage | null; trigger: HTMLElement }

export function openTicketChooser({ options, coverage, trigger }: ChooserArgs) {
  if (current?.open) return;
  const dialog = h('dialog', 'tk-dialog');
  dialog.setAttribute('aria-labelledby', 'tkTitle');
  const close = h('button', 'tk-close', kIcon('close', 18));
  close.type = 'button';
  close.setAttribute('aria-label', 'Close');
  close.addEventListener('click', () => dialog.close());
  const rows = options.map((o) => {
    // the trip is in the first link only: the others open the network's page or the app's, and the note says so
    // (a name stays as it is: Arcobaleno, Ostwind, EasyRide are no words to translate; SBB's is, CFF and FFS)
    const name = h('b', null, o.label);
    if (o.id !== 'sbb') name.translate = false;
    const a = h('a', 'tk-opt', h('span', 'tk-opt-text', name, h('small', null, o.note), kSaid(', '), kSaid('Opens in a new tab')), kIcon('go', 18));
    a.href = o.url;
    a.target = '_blank';
    a.rel = o.id === 'sbb' ? 'noopener' : 'noopener noreferrer';
    return a;
  });
  const network = coverage?.name ? h('b', null, coverage.name) : null;
  if (network) network.translate = false; // (the network's name: "Ostwind", not "Vent d'est")
  const note = coverage ? h('p', 'tk-cover ' + coverage.kind, network ? [network, ' · '] : null, coverage.text) : null;
  dialog.append(h('div', 'tk-shell',
    h('header', 'tk-head', h('h2', null, 'Ways to buy'), close),
    note, h('div', 'tk-list', ...rows),
    h('p', 'tk-foot', 'Only the SBB link carries the trip: its stops and time. The others open the service’s own page or app.')));
  dialog.querySelector('h2')!.id = 'tkTitle';
  // a press on the backdrop (the dialog itself, outside its sheet) closes it, as Esc does
  let pressed = false;
  dialog.addEventListener('pointerdown', (e) => { pressed = e.target === dialog; });
  dialog.addEventListener('click', (e) => { if (pressed && e.target === dialog) dialog.close(); pressed = false; });
  dialog.addEventListener('close', () => {
    if (current === dialog) current = null;
    dialog.remove();
    layer.closed(); // (the history follows: Back is not left holding an entry for it)
    // (back on the button that opened it, if it is still there to be used: not gone, hidden or under another layer)
    if (trigger.isConnected && trigger.getClientRects().length && !trigger.closest('[inert]')) trigger.focus({ preventScroll: true });
  }, { once: true });
  current = dialog;
  document.body.append(dialog);
  dialog.showModal();
  layer.open();
}
/** The sheet is closed (the journey changed under it, or ended). */
export function closeTicketChooser() { current?.close(); }
