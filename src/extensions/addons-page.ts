// Settings › Add-ons (URL #settings/addons, so the back gesture closes it): every add-on of the catalog as a card.
// Not installed: "Get" downloads it and switches it on. Installed: a switch (off: everything it added goes at once)
// and "Remove". Each card says what it does, what it uses of the Kante engine and whether this page's engine has it,
// and why it is waiting, blocked or failed. It follows the host (EXTENSIONS.onChange) while it is open.
import { developerMode, mk } from '../dom.ts';
import { EXTENSIONS } from './runtime.ts';
import { KANTE } from '../engine.ts';
import { showToast } from '../toast.ts';
import { setIcon } from './settings-ui.ts';
import { LAYERS } from '../layers.ts';
import type { ExtensionInfo, KanteUseState } from './host.ts';

const HASH = '#settings/addons';
const settingsPage = document.getElementById('settingsPage')!;
const main = settingsPage.querySelector<HTMLElement>('.set-inner')!;
const row = document.getElementById('setAddonsBtn')!;
const rowValue = document.getElementById('setAddonsVal')!;
const page = document.getElementById('addonsPage')!;
const back = document.getElementById('addonsBack')!;
const onGroup = document.getElementById('addonsOn')!;
const onHead = document.getElementById('addonsOnHead')!;
const getGroup = document.getElementById('addonsGet')!;
const getHead = document.getElementById('addonsGetHead')!;
const kanteNote = document.getElementById('addonsKante')!;

// Keep each settings subtree intact when the catalog redraws or an add-on moves between lists.
const preferences = new Map(Array.from(page.querySelectorAll<HTMLElement>('[data-addon-prefs]'),
  (group) => [group.dataset.addonPrefs!, group] as const));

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

/** Runs a change of the host; a failure says so (the card shows the state the host is in). */
function act(p: Promise<void>, failed: string) {
  p.catch((e: unknown) => showToast(`${failed} ${developerMode() && e instanceof Error && e.message ? `(${e.message})` : ''}`.trim(), 5000));
}

function card(x: ExtensionInfo): HTMLElement {
  const m = x.manifest;
  const box = mk('div', 'addon');
  box.setAttribute('role', 'listitem');
  box.dataset.addon = m.id;
  const top = mk('div', 'addon-top');
  const text = mk('span', 'set-text');
  const title = mk('b', undefined, m.name);
  title.id = `addonT-${m.id}`;
  text.append(title, mk('small', undefined, m.summary));
  top.append(setIcon(m.icon), text);
  if (x.installed) {
    const sw = mk('input', 'switch');
    sw.type = 'checkbox';
    sw.setAttribute('role', 'switch');
    sw.checked = x.enabled;
    sw.dataset.key = 'switch';
    sw.setAttribute('aria-labelledby', title.id);
    sw.addEventListener('change', () => act(EXTENSIONS.setEnabled(m.id, sw.checked), `${m.name} could not be switched ${sw.checked ? 'on' : 'off'}.`));
    top.append(sw);
  } else {
    const get = mk('button', 'addon-get', x.status === 'downloading' ? '…' : 'Get');
    get.type = 'button';
    get.dataset.key = 'get';
    get.disabled = x.status === 'downloading' || x.status === 'unsupported';
    get.classList.toggle('busy', x.status === 'downloading');
    get.setAttribute('aria-label', x.status === 'downloading' ? `Downloading ${m.name}` : `Get ${m.name}`); // (not "…")
    get.addEventListener('click', () => act(EXTENSIONS.install(m.id), `${m.name} could not be downloaded. Check your connection, then try again.`));
    top.append(get);
  }
  box.append(top);
  const details = mk('details', 'addon-about');
  const about = mk('summary', undefined, 'About this add-on');
  // which add-on, in its name for a screen reader ("About this add-on, 3D stations"): five of them say the same, and a
  // description is said last, after a pause
  about.id = `addonA-${m.id}`;
  about.setAttribute('aria-labelledby', `${about.id} ${title.id}`);
  details.append(about, mk('p', undefined, m.description));
  box.append(details);
  // what it uses of the Kante engine, and whether this page's engine has it
  const uses = [...(m.kante?.needs || []).map((u) => ({ ...u, needed: true })), ...(m.kante?.uses || []).map((u) => ({ ...u, needed: false }))];
  if (uses.length) {
    const list = mk('ul', 'addon-kante');
    list.dataset.devOnly = '';
    for (const u of uses) {
      const state = EXTENSIONS.kanteState(u.feature);
      const li = mk('li', undefined, `Kante engine${u.needed ? ' (needed)' : ''}: ${u.for} — ${KANTE_WORD[state]}`);
      li.dataset.state = state;
      list.append(li);
    }
    box.append(list);
  }
  const plainNote = { failed: 'Could not start this add-on.', blocked: 'Currently unavailable.', waiting: 'Connecting…' };
  const note = !developerMode() && (x.status === 'failed' || x.status === 'blocked' || x.status === 'waiting')
    ? plainNote[x.status] : x.note || STATUS_NOTE[x.status];
  if (note) {
    const p = mk('p', 'addon-note', note);
    p.classList.toggle('bad', x.status === 'failed' || x.status === 'blocked' || x.status === 'unsupported');
    p.setAttribute('role', 'status');
    box.append(p);
  }
  const acts = mk('div', 'addon-acts');
  if (x.installed && (x.status === 'failed' || x.status === 'blocked')) {
    const retry = mk('button', 'addon-act', 'Try again');
    retry.type = 'button';
    retry.dataset.key = 'retry';
    retry.addEventListener('click', () => act(EXTENSIONS.retry(m.id), `${m.name} could not be started.`));
    acts.append(retry);
  }
  if (x.installed) {
    const remove = mk('button', 'addon-act', 'Remove');
    remove.type = 'button';
    remove.dataset.key = 'remove';
    remove.setAttribute('aria-label', `Remove ${m.name}`);
    remove.addEventListener('click', () => window.confirm(`Remove ${m.name}?`) && act(EXTENSIONS.uninstall(m.id), `${m.name} could not be removed.`));
    acts.append(remove);
  }
  if (acts.children.length) box.append(acts);
  const prefs = preferences.get(m.id);
  if (prefs) box.append(prefs);
  return box;
}

function renderValue() {
  const on = EXTENSIONS.list().filter((x) => x.installed && x.enabled).length;
  rowValue.textContent = on ? `${on} on` : 'None';
}

function render() {
  renderValue();
  if (!pageOpen) return;
  // the focus stays on the same control of the same card across the redraw
  const focused = document.activeElement as HTMLElement | null;
  const focusAddon = focused?.closest<HTMLElement>('.addon')?.dataset.addon;
  const focusKey = focused?.dataset.key;
  // and the page where it was: the card pressed (or the first one in view) at the same height on the screen, and an
  // "About this add-on" opened stays open (the page was emptied for a moment: it jumped 460 px up)
  const cards = () => [...page.querySelectorAll<HTMLElement>('.addon')];
  const top = page.getBoundingClientRect().top;
  const anchor = (focusAddon && page.querySelector<HTMLElement>(`.addon[data-addon="${focusAddon}"]`))
    || cards().find((c) => c.getBoundingClientRect().bottom > top);
  const anchorId = anchor?.dataset.addon, anchorAt = anchor?.getBoundingClientRect().top;
  const opened = new Set([...page.querySelectorAll<HTMLDetailsElement>('.addon details.addon-about[open]')].map((d) => d.closest<HTMLElement>('.addon')?.dataset.addon));
  const scrolled = page.scrollTop;
  const all = EXTENSIONS.list();
  const installed = all.filter((x) => x.installed), available = all.filter((x) => !x.installed);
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
    const card = page.querySelector<HTMLElement>(`.addon[data-addon="${focusAddon}"]`);
    // after Get, the switch; after Remove, the Get button
    const target = focused && card?.contains(focused) ? focused : card && (card.querySelector<HTMLElement>(`[data-key="${focusKey}"]`) || card.querySelector<HTMLElement>('[data-key="switch"], [data-key="get"]'));
    if (target && target !== document.activeElement) target.focus({ preventScroll: true });
  }
}

let pageOpen = false;
function show() {
  pageOpen = true;
  render();
  main.inert = true;
  page.scrollTop = 0;
  page.classList.add('open');
  page.setAttribute('aria-hidden', 'false');
  back.focus({ preventScroll: true });
}
function hide() {
  pageOpen = false;
  page.classList.remove('open');
  page.setAttribute('aria-hidden', 'true');
  main.inert = false;
  if (settingsPage.classList.contains('open')) row.focus({ preventScroll: true });
}
// A layer of the Back stack (src/layers.ts) above Settings, at #settings/addons (settings.ts reads the address)
const layer = LAYERS.kind('addons', {
  close: () => { if (pageOpen) hide(); },
  reopen: () => { if (!settingsPage.classList.contains('open')) return false; if (!pageOpen) show(); return true; },
});
function open() {
  if (!pageOpen) show();
  layer.open({ h: HASH.slice(1) });
}
function close() {
  layer.close();
}

export function start() {
  row.addEventListener('click', open);
  back.addEventListener('click', close);
  page.addEventListener('keydown', (e) => {
    if (e.key !== 'Escape') return;
    e.stopPropagation(); // not the settings page's Escape
    close();
  });
  EXTENSIONS.onChange(render);
  KANTE.onMeta(() => render());
  renderValue();
}
