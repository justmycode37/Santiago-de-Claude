// In-memory page, clock and translator for web tests and example trips.
import fs from 'node:fs';
import { mock } from 'node:test';
import { useBackend } from '../src/store.ts';
import { LANGUAGE } from '../src/storage-names.ts';
import { memStorage, nothing } from './test-util.mts';

type MutRec =
  | { type: 'childList'; addedNodes: FNode[] }
  | { type: 'characterData'; target: FNode }
  | { type: 'attributes'; target: FEl; attributeName: string };
type Handler = (e: object) => void;
export type FNode = FEl | FText;
const obs: Observer[] = [];
class Observer {
  recs: MutRec[] = [];
  root: FEl | null = null;
  filter: string[] = [];
  queued = false;
  cb: (l: MutRec[]) => void;
  constructor(cb: (l: MutRec[]) => void) {
    this.cb = cb;
  }
  observe(root: FEl, opts: { attributeFilter?: string[] }) {
    [this.root, this.filter] = [root, opts.attributeFilter || []];
    obs.push(this);
  }
  takeRecords() {
    return this.recs.splice(0);
  }
}
function changed(at: FNode, r: MutRec) {
  for (const o of obs) {
    if (!o.root?.contains(at) || (r.type === 'attributes' && !o.filter.includes(r.attributeName))) continue;
    o.recs.push(r);
    if (o.queued) continue;
    o.queued = true;
    queueMicrotask(() => {
      o.queued = false;
      const list = o.takeRecords();
      if (list.length) o.cb(list);
    });
  }
}
const detach = (n: FNode) => {
  if (n.parentNode) n.parentNode.childNodes.splice(n.parentNode.childNodes.indexOf(n), 1);
  n.parentNode = null;
};
let docBody: FEl | null = null;
export class FText {
  nodeType = 3;
  parentNode: FEl | null = null;
  text: string;
  constructor(text: string) {
    this.text = text;
  }
  get parentElement() {
    return this.parentNode;
  }
  get isConnected() {
    return !!docBody?.contains(this);
  }
  get data() {
    return this.text;
  }
  set data(v: string) {
    this.text = v;
    changed(this, { type: 'characterData', target: this });
  }
  get textContent() {
    return this.text;
  }
  remove() {
    detach(this);
  }
}
const isA = (el: FEl, p: string) => {
  const tag = /^[a-z][a-z0-9]*/i.exec(p);
  if (tag && tag[0].toLowerCase() !== el.tagName) return false;
  return [...p.matchAll(/\.([\w-]+)|#([\w-]+)|\[([\w-]+)(?:="([^"]*)")?\]/g)].every((m) =>
    m[1]
      ? el.classList.contains(m[1])
      : m[2]
        ? el.id === m[2]
        : m[4] === undefined
          ? el.hasAttribute(m[3])
          : el.getAttribute(m[3]) === m[4],
  );
};
const fits = (el: FEl, p: string[], i = p.length - 1): boolean => {
  if (!isA(el, p[i])) return false;
  if (!i) return true;
  if (p[i - 1] === '>') return !!el.parentNode && fits(el.parentNode, p, i - 2);
  for (let q = el.parentNode; q; q = q.parentNode) if (fits(q, p, i - 1)) return true;
  return false;
};
export class FEl {
  nodeType = 1;
  parentNode: FEl | null = null;
  tagName: string;
  childNodes: FNode[] = [];
  attrs = new Map<string, string>();
  listeners = new Map<string, Handler[]>();
  dataset: Record<string, string> = {};
  style = { setProperty: nothing, removeProperty: nothing } as Record<string, unknown>;
  hidden = false;
  content: { firstChild: FNode | null } = { firstChild: null };
  constructor(tag: string) {
    this.tagName = tag.toLowerCase();
  }
  get parentElement() {
    return this.parentNode;
  }
  get isConnected() {
    return !!docBody?.contains(this);
  }
  getAttribute(name: string) {
    return this.attrs.get(name) ?? null;
  }
  hasAttribute(name: string) {
    return this.attrs.has(name);
  }
  setAttribute(name: string, value: string) {
    this.attrs.set(name, String(value));
    changed(this, { type: 'attributes', target: this, attributeName: name });
  }
  removeAttribute(name: string) {
    this.attrs.delete(name);
  }
  get className() {
    return this.getAttribute('class') || '';
  }
  set className(v: string) {
    this.setAttribute('class', v);
  }
  get id() {
    return this.getAttribute('id') || '';
  }
  set id(v: string) {
    this.setAttribute('id', v);
  }
  get title() {
    return this.getAttribute('title') || '';
  }
  set title(v: string) {
    this.setAttribute('title', v);
  }
  get placeholder() {
    return this.getAttribute('placeholder') || '';
  }
  set placeholder(v: string) {
    this.setAttribute('placeholder', v);
  }
  get alt() {
    return this.getAttribute('alt') || '';
  }
  set alt(v: string) {
    this.setAttribute('alt', v);
  }
  get translate() {
    return this.getAttribute('translate') !== 'no';
  }
  set translate(v: boolean) {
    this.setAttribute('translate', v ? 'yes' : 'no');
  }
  get classList() {
    const has = (c: string) => this.className.split(/\s+/).includes(c);
    const set = (c: string, on: boolean) => {
      this.className = [...new Set(this.className.split(/\s+/).filter((x) => x && x !== c)), ...(on ? [c] : [])].join(
        ' ',
      );
    };
    return {
      contains: has,
      add: (c: string) => set(c, true),
      remove: (c: string) => set(c, false),
      toggle: (c: string, on = !has(c)) => (set(c, on), on),
    };
  }
  put(at: number, kids: (FNode | string)[]) {
    const nodes = kids.flatMap((k) =>
      typeof k === 'string' ? [new FText(k)] : k instanceof FEl && k.tagName === '#fragment' ? [...k.childNodes] : [k],
    );
    nodes.forEach((n) => (detach(n), (n.parentNode = this)));
    this.childNodes.splice(Math.min(at, this.childNodes.length), 0, ...nodes);
    if (nodes.length) changed(this, { type: 'childList', addedNodes: nodes });
  }
  append = (...kids: (FNode | string)[]) => this.put(this.childNodes.length, kids);
  prepend = (...kids: (FNode | string)[]) => this.put(0, kids);
  after = (...kids: (FNode | string)[]) => this.parentNode!.put(this.parentNode!.childNodes.indexOf(this) + 1, kids);
  appendChild = (kid: FNode) => (this.append(kid), kid);
  remove = () => detach(this);
  replaceChildren(...kids: (FNode | string)[]) {
    this.childNodes.forEach((n) => (n.parentNode = null));
    this.childNodes = [];
    this.append(...kids);
  }
  get children() {
    return this.childNodes.filter((n): n is FEl => n instanceof FEl);
  }
  get firstChild() {
    return this.childNodes[0] || null;
  }
  get textContent() {
    return this.childNodes.map((n) => n.textContent).join('');
  }
  set textContent(v: string) {
    this.replaceChildren(...(v ? [String(v)] : []));
  }
  get innerHTML(): string {
    return this.childNodes.map((n) => (n instanceof FEl ? n.outerHTML : n.data)).join('');
  }
  set innerHTML(html: string) {
    const m = /^<([a-z]+)(?: class="([^"]*)")?/.exec(html);
    if (!m) throw new Error(`unsupported HTML: ${html.slice(0, 60)}`);
    const e = new FEl(m[1]);
    if (m[2]) e.className = m[2];
    if (this.tagName === 'template') this.content = { firstChild: e };
    else this.replaceChildren(e);
  }
  contains(n: FNode | null) {
    for (let p = n; p; p = p.parentNode) if (p === this) return true;
    return false;
  }
  matches = (sel: string) =>
    sel.split(',').some((s) =>
      fits(
        this,
        s
          .trim()
          .replace(/\s*>\s*/g, ' > ')
          .split(/\s+/),
      ),
    );
  closest(sel: string) {
    for (let p: FEl | null = this; p; p = p.parentNode) if (p.matches(sel)) return p;
    return null;
  }
  below = (skip?: (n: FNode) => boolean): FNode[] =>
    this.childNodes.flatMap((n) => (skip?.(n) ? [] : [n, ...(n instanceof FEl ? n.below(skip) : [])]));
  querySelectorAll = (sel: string) => this.below().filter((n): n is FEl => n instanceof FEl && n.matches(sel));
  querySelector = (sel: string) => this.querySelectorAll(sel)[0] || null;
  addEventListener = (type: string, fn: Handler) => this.listeners.set(type, [...(this.listeners.get(type) || []), fn]);
  removeEventListener = nothing;
  dispatch = (type: string, more: object = {}) =>
    (this.listeners.get(type) || []).forEach((fn) =>
      fn({ type, target: this, currentTarget: this, preventDefault: nothing, stopPropagation: nothing, ...more }),
    );
  click = () => this.dispatch('click');
  showModal = nothing;
  close = () => this.dispatch('close');
  focus = () => {
    if (this.isConnected) (globalThis as unknown as { document: { activeElement: FEl } }).document.activeElement = this;
  };
  get outerHTML(): string {
    return `<${this.tagName}${[...this.attrs, ...Object.entries(this.dataset)].map(([k, v]) => ` ${k}="${v}"`).join('')}>${this.innerHTML}</${this.tagName}>`;
  }
  getBoundingClientRect = () => ({ top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 });
}
export class FButton extends FEl {}

export function setupTranslateDom(extra: Record<string, unknown> = {}) {
  const html = new FEl('html'),
    body = (docBody = new FEl('body')),
    byId = new Map<string, FEl>();
  html.append(body);
  const el = (tag: string, id: string, attrs: Record<string, string> = {}) => {
    const e = new FEl(tag);
    e.id = id;
    for (const k in attrs) e.setAttribute(k, attrs[k]);
    return byId.set(id, e).get(id)!;
  };
  const NodeFilter = { SHOW_ELEMENT: 1, SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 };
  const page = {
    body,
    documentElement: html,
    activeElement: body,
    currentScript: null,
    hidden: false,
    baseURI: 'https://app.test/',
    addEventListener: nothing,
    removeEventListener: nothing,
    createElement: (tag: string) => (tag === 'button' ? new FButton(tag) : new FEl(tag)),
    createElementNS: (_ns: string, tag: string) => new FEl(tag),
    createDocumentFragment: () => new FEl('#fragment'),
    getElementById: (id: string) => byId.get(id) || el('div', id),
    querySelector: (sel: string) => body.querySelector(sel),
    querySelectorAll: (sel: string) => body.querySelectorAll(sel),
    createTreeWalker: (root: FEl, _show: number, filter?: { acceptNode(n: FNode): number }) => {
      const list = root.below(filter && ((n) => filter.acceptNode(n) === NodeFilter.FILTER_REJECT));
      let i = 0;
      return {
        currentNode: root as FNode,
        nextNode() {
          return (this.currentNode = list[i++] || null!) || null;
        },
      };
    },
  };
  const asked: string[] = [],
    files = new Map<string, unknown>();
  const DE: Record<string, string> = JSON.parse(
    fs.readFileSync(new URL('../../../shared/i18n/de.json', import.meta.url), 'utf8'),
  );
  const tr = (en: string) => DE[en] ?? `de: ${en}`;
  const fetched = async (url: unknown, init?: { body?: URLSearchParams }) => {
    const u = String(url),
      file = files.get(u.replace('https://app.test/', ''));
    if (u.endsWith('/i18n/de.json')) return { ok: true, status: 200, json: async () => DE };
    if (file) return { ok: true, status: 200, json: async () => file };
    if (!u.startsWith('https://translate.googleapis.com/')) return { ok: false, status: 404, json: async () => ({}) };
    const q = new URLSearchParams(init!.body).getAll('q');
    asked.push(...q);
    return { ok: true, status: 200, json: async () => q.map((t) => `de: ${t}`) };
  };
  useBackend(memStorage({ [LANGUAGE]: 'de' }));
  Object.assign(globalThis, {
    document: page,
    window: globalThis,
    location: { href: 'https://app.test/' },
    Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 },
    NodeFilter,
    MutationObserver: Observer,
    HTMLElement: FEl,
    HTMLButtonElement: FButton,
    Element: FEl,
    fetch: fetched,
    addEventListener: nothing,
    removeEventListener: nothing,
    innerHeight: 800,
    requestAnimationFrame: (f: () => void) => f(),
    ...extra,
  });
  // The app's timers go by a clock that only wait() moves on, 10 ms at a time; what each step set off is done before the next.
  mock.timers.enable({ apis: ['setTimeout', 'setInterval'] });
  const mocked = setTimeout;
  globalThis.setTimeout = ((fn: () => void, ms = 0, ...args: []) => mocked(fn, ms, ...args)) as typeof setTimeout; // (the mock never fires one set without a delay)
  const wait = async (ms = 250) => {
    for (let t = 0; t < ms; t += 10) {
      mock.timers.tick(10);
      await new Promise(setImmediate);
    }
  };
  return { body, el, asked, DE, tr, files, wait };
}
