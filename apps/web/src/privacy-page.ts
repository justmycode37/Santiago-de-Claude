// Settings › Privacy (#settings/privacy), made as it is first opened: a page to read, without a setting in it.
import { mk } from './dom.ts';
import {
  OWN_SERVER,
  PRIVACY,
  PRIVACY_FOOT,
  PRIVACY_INTRO,
  type PrivacyHost,
  type PrivacyPart,
} from './privacy-notice.ts';
const page = document.getElementById('privacyPage')!,
  back = document.getElementById('privacyBack')!,
  row = document.getElementById('setPrivacyBtn')!,
  settingsPage = document.getElementById('settingsPage')!,
  main = settingsPage.querySelector<HTMLElement>('.set-inner')!;
const asIs = <T extends HTMLElement>(el: T): T => Object.assign(el, { translate: false });
const withKids = <T extends HTMLElement>(el: T, ...kids: (Node | null)[]): T => (
  el.append(...kids.filter((k): k is Node => !!k)), el
);
function hostItem({ name, domains, gets }: PrivacyHost) {
  const title = mk('b', undefined, name);
  if (domains.length) asIs(title);
  return withKids(mk('li'), title, ...domains.map((d) => asIs(mk('code', undefined, d))), mk('span', undefined, gets));
}
function part({ head, intro, says, foot }: PrivacyPart, i: number) {
  const title = Object.assign(mk('h2', 'set-head', head), { id: `privacyHead${i}` }),
    group = mk('div', 'set-group priv');
  group.setAttribute('role', 'group');
  group.setAttribute('aria-labelledby', title.id);
  if (intro)
    group.append(
      withKids(
        mk('p'),
        mk('span', undefined, intro[0]),
        asIs(mk('code', undefined, OWN_SERVER)),
        mk('span', undefined, intro[1]),
      ),
    );
  group.append(withKids(mk('ul'), ...says.map((s) => (typeof s === 'string' ? mk('li', undefined, s) : hostItem(s)))));
  return [title, group, ...(foot ? [mk('p', 'set-foot', foot)] : [])];
}
document
  .getElementById('privacyText')!
  .replaceChildren(
    mk('p', 'set-foot lang-note', PRIVACY_INTRO),
    ...PRIVACY.flatMap(part),
    ...PRIVACY_FOOT.map((t) => mk('p', 'set-foot', t)),
  );
let isOpen = false;
export function show(open: boolean) {
  if (open === isOpen) return;
  isOpen = open;
  main.inert = open;
  page.classList.toggle('open', open);
  page.setAttribute('aria-hidden', String(!open));
  if (open) (page.scrollTop = 0), back.focus({ preventScroll: true });
  else if (settingsPage.classList.contains('open')) row.focus({ preventScroll: true });
}
export function start(layer: { open(p?: { h?: string }): void; close(): void }) {
  row.addEventListener('click', () => (show(true), layer.open({ h: 'settings/privacy' })));
  back.addEventListener('click', () => layer.close());
  page.addEventListener('keydown', (e) => e.key === 'Escape' && (e.stopPropagation(), layer.close()));
}
