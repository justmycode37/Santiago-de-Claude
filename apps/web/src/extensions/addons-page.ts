import { developerMode, mk } from '../dom.ts';
import { h, kBtn } from '../app/sheet.ts';
import { EXTENSIONS } from './runtime.ts';
import { KANTE } from '../engine.ts';
import { showToast } from '../toast.ts';
import { attrs, setIcon, type ExtensionInfo, type KanteUseState } from './host.ts';
const [settingsPage, row, rowValue, page, back, onGroup, onHead, getGroup, getHead, kanteNote] = [
  'settingsPage',
  'setAddonsBtn',
  'setAddonsVal',
  'addonsPage',
  'addonsBack',
  'addonsOn',
  'addonsOnHead',
  'addonsGet',
  'addonsGetHead',
  'addonsKante',
].map((id) => document.getElementById(id)!);
const main = settingsPage.querySelector<HTMLElement>('.set-inner')!;
const preferences = new Map(
  Array.from(page.querySelectorAll<HTMLElement>('[data-addon-prefs]'), (g) => [g.dataset.addonPrefs!, g] as const),
);
const KANTE_WORD: Record<KanteUseState, string> = {
  on: 'this engine has it',
  missing: 'this engine doesn’t have it',
  unknown: 'waiting for the engine',
  off: 'the engine is off for this page',
};
const STATUS_NOTE: Partial<Record<ExtensionInfo['status'], string>> = {
  downloading: 'Downloading…',
  starting: 'Starting…',
};
const PLAIN_NOTE = {
  failed: 'Could not start this add-on.',
  blocked: 'Currently unavailable.',
  waiting: 'Connecting…',
};
const act = (p: Promise<void>, failed: string) =>
  p.catch((e: unknown) =>
    showToast(`${failed} ${developerMode() && e instanceof Error && e.message ? `(${e.message})` : ''}`.trim(), 5000),
  );
const actBtn = (
  key: string,
  cls: string,
  text: string,
  onClick: () => void,
  a?: Record<string, string>,
  disabled = false,
) => attrs(Object.assign(kBtn(cls, null, onClick, text), { disabled }), { 'data-key': key, ...a });
function card(x: ExtensionInfo): HTMLElement {
  const m = x.manifest,
    title = Object.assign(mk('b', undefined, m.name), { id: `addonT-${m.id}` }),
    busy = x.status === 'downloading';
  const ctrl = x.installed
    ? (() => {
        const sw = attrs(Object.assign(mk('input', 'switch'), { type: 'checkbox', checked: x.enabled }), {
          role: 'switch',
          'aria-labelledby': title.id,
          'data-key': 'switch',
        });
        sw.addEventListener('change', () =>
          act(EXTENSIONS.setEnabled(m.id, sw.checked), `${m.name} could not be switched ${sw.checked ? 'on' : 'off'}.`),
        );
        return sw;
      })()
    : actBtn(
        'get',
        busy ? 'addon-get busy' : 'addon-get',
        busy ? '…' : 'Get',
        () =>
          act(EXTENSIONS.install(m.id), `${m.name} could not be downloaded. Check your connection, then try again.`),
        { 'aria-label': busy ? `Downloading ${m.name}` : `Get ${m.name}` },
        busy || x.status === 'unsupported',
      );
  const about = attrs(Object.assign(mk('summary', undefined, 'About this add-on'), { id: `addonA-${m.id}` }), {
    'aria-labelledby': `addonA-${m.id} ${title.id}`,
  });
  const uses = [
    ...(m.kante?.needs || []).map((u) => ({ ...u, needed: true })),
    ...(m.kante?.uses || []).map((u) => ({ ...u, needed: false })),
  ];
  const note =
    !developerMode() && x.status in PLAIN_NOTE
      ? PLAIN_NOTE[x.status as keyof typeof PLAIN_NOTE]
      : x.note || STATUS_NOTE[x.status];
  const bad = x.status === 'failed' || x.status === 'blocked' || x.status === 'unsupported';
  return attrs(
    h(
      'div',
      'addon',
      h('div', 'addon-top', setIcon(m.icon), h('span', 'set-text', title, mk('small', undefined, m.summary)), ctrl),
      h('details', 'addon-about', about, mk('p', undefined, m.description)),
      uses.length
        ? attrs(
            h(
              'ul',
              'addon-kante',
              ...uses.map((u) =>
                ((state) =>
                  attrs(
                    mk('li', undefined, `Kante engine${u.needed ? ' (needed)' : ''}: ${u.for} — ${KANTE_WORD[state]}`),
                    { 'data-state': state },
                  ))(EXTENSIONS.kanteState(u.feature)),
              ),
            ),
            { 'data-dev-only': '' },
          )
        : null,
      note ? attrs(mk('p', bad ? 'addon-note bad' : 'addon-note', note), { role: 'status' }) : null,
      x.installed
        ? h(
            'div',
            'addon-acts',
            x.status === 'failed' || x.status === 'blocked'
              ? actBtn('retry', 'addon-act', 'Try again', () =>
                  act(EXTENSIONS.retry(m.id), `${m.name} could not be started.`),
                )
              : null,
            actBtn(
              'remove',
              'addon-act',
              'Remove',
              () =>
                window.confirm(`Remove ${m.name}?`) &&
                act(EXTENSIONS.uninstall(m.id), `${m.name} could not be removed.`),
              { 'aria-label': `Remove ${m.name}` },
            ),
          )
        : null,
      preferences.get(m.id) ?? null,
    ),
    { role: 'listitem', 'data-addon': m.id },
  );
}
const renderValue = () =>
  ((on) => (rowValue.textContent = on ? `${on} on` : 'None'))(
    EXTENSIONS.list().filter((x) => x.installed && x.enabled).length,
  );
let pageOpen = false;
function render() {
  renderValue();
  if (!pageOpen) return;
  const focused = document.activeElement as HTMLElement | null,
    focusAddon = focused?.closest<HTMLElement>('.addon')?.dataset.addon;
  const cards = () => [...page.querySelectorAll<HTMLElement>('.addon')],
    cardById = (id: string) => page.querySelector<HTMLElement>(`.addon[data-addon="${id}"]`);
  const anchor =
    (focusAddon && cardById(focusAddon)) ||
    cards().find((c) => c.getBoundingClientRect().bottom > page.getBoundingClientRect().top);
  const anchorId = anchor?.dataset.addon,
    anchorAt = anchor?.getBoundingClientRect().top,
    scrolled = page.scrollTop;
  const opened = new Set(
    [...page.querySelectorAll('.addon details.addon-about[open]')].map(
      (d) => d.closest<HTMLElement>('.addon')?.dataset.addon,
    ),
  );
  const all = EXTENSIONS.list(),
    installed = all.filter((x) => x.installed),
    available = all.filter((x) => !x.installed);
  onGroup.replaceChildren(...installed.map(card));
  getGroup.replaceChildren(...available.map(card));
  for (const c of cards())
    if (opened.has(c.dataset.addon)) c.querySelector('details.addon-about')?.setAttribute('open', '');
  const again = anchorId ? cardById(anchorId) : null;
  page.scrollTop =
    scrolled +
    (again && anchorAt != null ? again.getBoundingClientRect().top - anchorAt + (page.scrollTop - scrolled) : 0);
  onHead.hidden = onGroup.hidden = !installed.length;
  getHead.hidden = getGroup.hidden = !available.length;
  const host = KANTE.base ? KANTE.base.replace(/^https?:\/\//, '') : '';
  kanteNote.textContent = !KANTE.base
    ? 'The Kante engine is switched off for this page: add-ons work without its live data.'
    : `Live data for the add-ons comes from the Kante engine at ${host}, ${KANTE.ok() ? 'the same as the journeys’.' : 'which isn’t answering yet.'}`;
  if (!focusAddon) return;
  const c = cardById(focusAddon);
  const target =
    focused && c?.contains(focused)
      ? focused
      : c?.querySelector<HTMLElement>(`[data-key="${focused?.dataset.key}"]`) ||
        c?.querySelector<HTMLElement>('[data-key="switch"], [data-key="get"]');
  if (target && target !== document.activeElement) target.focus({ preventScroll: true });
}
function setOpen(open: boolean) {
  pageOpen = open;
  if (open) render(), (page.scrollTop = 0);
  main.inert = open;
  page.classList.toggle('open', open);
  page.setAttribute('aria-hidden', String(!open));
  if (open) back.focus({ preventScroll: true });
  else if (settingsPage.classList.contains('open')) row.focus({ preventScroll: true });
}
export function setAddonsOpen(open: boolean) {
  if (open !== pageOpen) setOpen(open);
}
export function start(layer: { open(p?: { h?: string }): void; close(): void }) {
  row.addEventListener('click', () => (pageOpen || setOpen(true), layer.open({ h: 'settings/addons' })));
  back.addEventListener('click', () => layer.close());
  page.addEventListener('keydown', (e) => e.key === 'Escape' && (e.stopPropagation(), layer.close()));
  EXTENSIONS.onChange(render);
  KANTE.onMeta(render);
  renderValue();
}
