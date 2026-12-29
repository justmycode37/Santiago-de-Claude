// A card of the new look over the page: a <dialog>, on a phone at the foot, on a desktop in the column. Back, Escape and a tap beside it close it.
import { h, kBtn } from '../app/ui-bits.ts';
import { LAYERS } from '../layers.ts';
import { icon } from './icons.ts';
const layer = LAYERS.kind('look-card', { close: () => open?.close() });
let open: HTMLDialogElement | null = null;
export function openCard(title: string, kids: (Node | string)[], cls = '') {
  open?.close();
  const head = h('h2', null, title),
    el = h(
      'dialog',
      `look-dialog ${cls}`.trim(),
      h(
        'div',
        'look-dialog-in',
        h(
          'div',
          'look-dialog-head',
          head,
          kBtn('look-close', 'Close', () => el.close(), icon('close', 20)),
        ),
        ...kids,
      ),
    );
  head.id = 'lookDialogTitle';
  el.setAttribute('aria-labelledby', head.id);
  el.addEventListener('click', (e) => {
    if (e.target === el) el.close();
  });
  el.addEventListener('close', () => {
    el.remove();
    if (open !== el) return;
    open = null;
    layer.closed();
  });
  document.body.append(el);
  open = el;
  el.showModal();
  layer.open();
  return el;
}
