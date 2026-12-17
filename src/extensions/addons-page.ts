import { developerMode, mk } from '../dom.ts';
import { h } from '../app/sheet.ts';
import { EXTENSIONS } from './runtime.ts';
import { KANTE } from '../engine.ts';
import { showToast } from '../toast.ts';
import { attrs, setIcon, type ExtensionInfo, type KanteUseState } from './host.ts';
import { LAYERS } from '../layers.ts';

const byId = (id: string) => document.getElementById(id)!;
const settingsPage = byId('settingsPage'), main = settingsPage.querySelector<HTMLElement>('.set-inner')!;
const row = byId('setAddonsBtn'), rowValue = byId('setAddonsVal'), page = byId('addonsPage'), back = byId('addonsBack');
const onGroup = byId('addonsOn'), onHead = byId('addonsOnHead'), getGroup = byId('addonsGet'), getHead = byId('addonsGetHead'), kanteNote = byId('addonsKante');
const preferences = new Map(Array.from(page.querySelectorAll<HTMLElement>('[data-addon-prefs]'), (g) => [g.dataset.addonPrefs!, g] as const));

const KANTE_WORD: Record<KanteUseState, string> = {
  on: 'this engine has it', missing: 'this engine doesn’t have it',
  unknown: 'waiting for the engine', off: 'the engine is off for this page',
};
const STATUS_NOTE: Partial<Record<ExtensionInfo['status'], string>> = { downloading: 'Downloading…', starting: 'Starting…' };
const PLAIN_NOTE = { failed: 'Could not start this add-on.', blocked: 'Currently unavailable.', waiting: 'Connecting…' };

const act = (p: Promise<void>, failed: string) =>
  p.catch((e: unknown) => showToast(`${failed} ${developerMode() && e instanceof Error && e.message ? `(${e.message})` : ''}`.trim(), 5000));

function card(x: ExtensionInfo): HTMLElement {
  const m = x.manifest, title = Object.assign(mk('b', undefined, m.name), { id: `addonT-${m.id}` });
  let ctrl: HTMLElement;
  if (x.installed) {
    const sw = attrs(Object.assign(mk('input', 'switch'), { type: 'checkbox', checked: x.enabled }), { role: 'switch', 'aria-labelledby': title.id });
    sw.dataset.key = 'switch';
    sw.addEventListener('change', () => act(EXTENSIONS.setEnabled(m.id, sw.checked), `${m.name} could not be switched ${sw.checked ? 'on' : 'off'}.`));
    ctrl = sw;
  } else {
    const busy = x.status === 'downloading';
    const get = attrs(Object.assign(mk('button', busy ? 'addon-get busy' : 'addon-get', busy ? '…' : 'Get'), { type: 'button', disabled: busy || x.status === 'unsupported' }),
      { 'aria-label': busy ? `Downloading ${m.name}` : `Get ${m.name}` });
    get.dataset.key = 'get';
    get.addEventListener('click', () => act(EXTENSIONS.install(m.id), `${m.name} could not be downloaded. Check your connection, then try again.`));
    ctrl = get;
  }
  const about = attrs(Object.assign(mk('summary', undefined, 'About this add-on'), { id: `addonA-${m.id}` }), { 'aria-labelledby': `addonA-${m.id} ${title.id}` });
  const box = attrs(h('div', 'addon', h('div', 'addon-top', setIcon(m.icon), h('span', 'set-text', title, mk('small', undefined, m.summary)), ctrl),
    h('details', 'addon-about', about, mk('p', undefined, m.description))), { role: 'listitem' });
  box.dataset.addon = m.id;

  const uses = [...(m.kante?.needs || []).map((u) => ({ ...u, needed: true })), ...(m.kante?.uses || []).map((u) => ({ ...u, needed: false }))];
  if (uses.length) {
    const list = h('ul', 'addon-kante', ...uses.map((u) => {
      const state = EXTENSIONS.kanteState(u.feature);
      const li = mk('li', undefined, `Kante engine${u.needed ? ' (needed)' : ''}: ${u.for} — ${KANTE_WORD[state]}`);
      li.dataset.state = state;
      return li;
    }));
    list.dataset.devOnly = '';
    box.append(list);
  }
  const note = !developerMode() && x.status in PLAIN_NOTE ? PLAIN_NOTE[x.status as keyof typeof PLAIN_NOTE] : x.note || STATUS_NOTE[x.status];
  if (note) {
    const bad = x.status === 'failed' || x.status === 'blocked' || x.status === 'unsupported';
    box.append(attrs(mk('p', bad ? 'addon-note bad' : 'addon-note', note), { role: 'status' }));
  }
  if (x.installed) {
    const acts = mk('div', 'addon-acts');
    if (x.status === 'failed' || x.status === 'blocked') {
      const retry = Object.assign(mk('button', 'addon-act', 'Try again'), { type: 'button' });
      retry.dataset.key = 'retry';
      retry.addEventListener('click', () => act(EXTENSIONS.retry(m.id), `${m.name} could not be started.`));
      acts.append(retry);
    }
    const remove = attrs(Object.assign(mk('button', 'addon-act', 'Remove'), { type: 'button' }), { 'aria-label': `Remove ${m.name}` });
    remove.dataset.key = 'remove';
    remove.addEventListener('click', () => window.confirm(`Remove ${m.name}?`) && act(EXTENSIONS.uninstall(m.id), `${m.name} could not be removed.`));
    acts.append(remove);
    box.append(acts);
  }
  const prefs = preferences.get(m.id);
  if (prefs) box.append(prefs);
  return box;
}

const renderValue = () => {
  const on = EXTENSIONS.list().filter((x) => x.installed && x.enabled).length;
  rowValue.textContent = on ? `${on} on` : 'None';
};

let pageOpen = false;
function render() {
  renderValue();
  if (!pageOpen) return;
  const focused = document.activeElement as HTMLElement | null;
  const focusAddon = focused?.closest<HTMLElement>('.addon')?.dataset.addon, focusKey = focused?.dataset.key;
  const cards = () => [...page.querySelectorAll<HTMLElement>('.addon')];
  const top = page.getBoundingClientRect().top;
  const anchor = (focusAddon && page.querySelector<HTMLElement>(`.addon[data-addon="${focusAddon}"]`)) || cards().find((c) => c.getBoundingClientRect().bottom > top);
  const anchorId = anchor?.dataset.addon, anchorAt = anchor?.getBoundingClientRect().top, scrolled = page.scrollTop;
  const opened = new Set([...page.querySelectorAll<HTMLDetailsElement>('.addon details.addon-about[open]')].map((d) => d.closest<HTMLElement>('.addon')?.dataset.addon));
  const all = EXTENSIONS.list(), installed = all.filter((x) => x.installed), available = all.filter((x) => !x.installed);
  onGroup.replaceChildren(...installed.map(card));
  getGroup.replaceChildren(...available.map(card));
  for (const c of cards()) if (opened.has(c.dataset.addon)) c.querySelector<HTMLDetailsElement>('details.addon-about')?.setAttribute('open', '');
  const again = anchorId ? page.querySelector<HTMLElement>(`.addon[data-addon="${anchorId}"]`) : null;
  page.scrollTop = scrolled + (again && anchorAt != null ? again.getBoundingClientRect().top - anchorAt + (page.scrollTop - scrolled) : 0);
  onHead.hidden = onGroup.hidden = !installed.length;
  getHead.hidden = getGroup.hidden = !available.length;
  const host = KANTE.base ? KANTE.base.replace(/^https?:\/\//, '') : '';
  kanteNote.textContent = !KANTE.base ? 'The Kante engine is switched off for this page: add-ons work without its live data.'
    : KANTE.ok() ? `Live data for the add-ons comes from the Kante engine at ${host}, the same as the journeys’.`
      : `Live data for the add-ons comes from the Kante engine at ${host}, which isn’t answering yet.`;
  if (focusAddon) {
    const c = page.querySelector<HTMLElement>(`.addon[data-addon="${focusAddon}"]`);
    const target = focused && c?.contains(focused) ? focused : c?.querySelector<HTMLElement>(`[data-key="${focusKey}"]`) || c?.querySelector<HTMLElement>('[data-key="switch"], [data-key="get"]');
    if (target && target !== document.activeElement) target.focus({ preventScroll: true });
  }
}

function show() {
  pageOpen = true; render(); main.inert = true; page.scrollTop = 0;
  page.classList.add('open'); page.setAttribute('aria-hidden', 'false'); back.focus({ preventScroll: true });
}
function hide() {
  pageOpen = false; page.classList.remove('open'); page.setAttribute('aria-hidden', 'true'); main.inert = false;
  if (settingsPage.classList.contains('open')) row.focus({ preventScroll: true });
}

const layer = LAYERS.kind('addons', {
  close: () => { if (pageOpen) hide(); },
  reopen: () => { if (!settingsPage.classList.contains('open')) return false; if (!pageOpen) show(); return true; },
});

export function start() {
  row.addEventListener('click', () => { if (!pageOpen) show(); layer.open({ h: 'settings/addons' }); });
  back.addEventListener('click', () => layer.close());
  page.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.stopPropagation(); layer.close(); } });
  EXTENSIONS.onChange(render);
  KANTE.onMeta(() => render());
  renderValue();
}
