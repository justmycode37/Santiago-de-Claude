// Rows and sections for the Settings page, as the page's own are written (index.html: .set-row, .set-group…), for the
// add-ons' parts of it ('settings.parts', slots.ts). A switch with `setting` is one of the saved settings (settings.ts
// draws and saves it like the page's own); one with `id` is the add-on's to handle.
import type { ExtensionManifest } from './api.ts';

type Icon = ExtensionManifest['icon'];
let uid = 0;

function el<K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string, text?: string): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
}

/** The coloured tile with a stroked glyph at the start of a row. */
export function setIcon(icon: Icon): HTMLElement {
  const ic = el('span', 'set-ic');
  ic.setAttribute('aria-hidden', 'true');
  ic.style.setProperty('--c', icon.color);
  if (icon.ink) ic.style.setProperty('--f', icon.ink);
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  path.setAttribute('d', icon.path);
  svg.append(path);
  ic.append(svg);
  return ic;
}

function text(title: string, note?: string): { box: HTMLElement; titleId: string; noteId: string | null } {
  const n = ++uid;
  const box = el('span', 'set-text');
  const b = el('b', undefined, title);
  b.id = `extSetT${n}`;
  box.append(b);
  let noteId: string | null = null;
  if (note) {
    const small = el('small', undefined, note);
    small.id = noteId = `extSetD${n}`;
    box.append(small);
  }
  return { box, titleId: b.id, noteId };
}

/** A row with a switch: `setting` (a key of the saved settings) or `id` (the add-on reads and sets it itself). */
export function switchRow(o: { setting?: string; id?: string; title: string; note?: string; icon?: Icon }): HTMLLabelElement {
  const row = el('label', 'set-row');
  const t = text(o.title, o.note);
  const input = el('input', 'switch');
  input.type = 'checkbox';
  input.setAttribute('role', 'switch');
  if (o.setting) input.dataset.setting = o.setting;
  if (o.id) input.id = o.id;
  input.setAttribute('aria-labelledby', t.titleId);
  if (t.noteId) input.setAttribute('aria-describedby', t.noteId);
  row.append(...(o.icon ? [setIcon(o.icon)] : []), t.box, input);
  return row;
}

/** A row that opens something (a chevron at the end); `note` can be changed later through the returned `small`. */
export function navRow(o: { title: string; note?: string; onClick: () => void }): { row: HTMLButtonElement; note: HTMLElement | null } {
  const row = el('button', 'set-row set-nav');
  row.type = 'button';
  row.setAttribute('aria-haspopup', 'dialog');
  const t = text(o.title, o.note ?? ' ');
  const chev = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  chev.setAttribute('class', 'set-chev');
  chev.setAttribute('viewBox', '0 0 24 24');
  chev.setAttribute('aria-hidden', 'true');
  chev.innerHTML = '<path d="M9 5l7 7-7 7" />';
  row.append(t.box, chev);
  row.addEventListener('click', o.onClick);
  return { row, note: t.box.querySelector('small') };
}

/** A section: its heading, a group of rows, and notes under it. */
export function section(o: { title: string; rows: HTMLElement[]; notes?: string[] }): HTMLElement {
  const box = el('div');
  const head = el('h2', 'set-head', o.title);
  head.id = `extSetH${++uid}`;
  const group = el('div', 'set-group');
  group.setAttribute('role', 'group');
  group.setAttribute('aria-labelledby', head.id);
  group.append(...o.rows);
  box.append(head, group, ...(o.notes || []).map((n) => el('p', 'set-foot', n)));
  return box;
}
