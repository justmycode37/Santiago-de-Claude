// An element's accessible name as a screen reader gets it (the parts of the W3C accname computation the app uses:
// aria-labelledby, aria-label, an img's alt, else its content without what is aria-hidden or hidden), on the tests'
// stand-ins for the page (tools/test_translate_*.mts, test_addon_names.mts). And where its words come from: the text
// of an element marked translate="no", or the text right inside one of translate.ts's NAMES (both never sent to the
// page's translation, src/translate.ts), or not.
import fs from 'node:fs';

export interface ANode {
  nodeType: number;
  textContent: string | null;
  childNodes?: ANode[];
  tagName?: string;
  hidden?: boolean;
  getAttribute?(name: string): string | null;
  matches?(sel: string): boolean;
}
const NAMES = /^const NAMES = ((?:'[^']*'(?:\s*\+\s*)?)+);/m.exec(fs.readFileSync(new URL('../src/translate.ts', import.meta.url), 'utf8'))![1]
  .split(/'\s*\+\s*'/).join('').replace(/'/g, '');
const isEl = (n: ANode): n is ANode & { childNodes: ANode[]; getAttribute(name: string): string | null } => n.nodeType === 1;

function byId(root: ANode, id: string): ANode | null {
  if (isEl(root) && root.getAttribute('id') === id) return root;
  for (const c of (isEl(root) && root.childNodes) || []) { const f = byId(c, id); if (f) return f; }
  return null;
}
/** What `n` adds to a name; the text of each translate="no" element in it put in `kept`. `ref`: reached by an
 *  aria-labelledby (which may name what is hidden). */
function content(n: ANode, ref: boolean, kept: string[]): string {
  if (!isEl(n)) return n.textContent ?? '';
  if (n.getAttribute('aria-hidden') === 'true' || (!ref && (n.hidden || n.getAttribute('hidden') != null))) return '';
  const label = n.getAttribute('aria-label');
  if (label) return label; // (a badge: role="img")
  if (n.tagName === 'svg') return '';
  const text = n.childNodes.map((c) => content(c, ref, kept)).join('');
  if (n.getAttribute('translate') === 'no') kept.push(text);
  else if (n.matches?.(NAMES)) kept.push(n.childNodes.filter((c) => c.nodeType === 3).map((c) => c.textContent).join(''));
  return text;
}
const tidy = (s: string) => s.replace(/\s+/g, ' ').trim();

/** `el`'s name, and the texts in it that are kept from the page's translation. `root`: where its aria-labelledby
 *  ids are looked for. */
export function accessible(el: ANode, root: ANode): { name: string; kept: string[] } {
  const kept: string[] = [];
  if (!isEl(el)) return { name: tidy(el.textContent ?? ''), kept };
  const ids = el.getAttribute('aria-labelledby');
  if (ids) {
    const name = ids.split(/\s+/).map((id) => { const t = byId(root, id); return t ? content(t, true, kept) : ''; }).join(' ');
    return { name: tidy(name), kept: kept.map(tidy) };
  }
  const label = el.getAttribute('aria-label');
  if (label) return { name: tidy(label), kept };
  if (el.tagName === 'img') return { name: tidy(el.getAttribute('alt') ?? ''), kept };
  return { name: tidy(el.childNodes.map((c) => content(c, false, kept)).join('')), kept: kept.map(tidy) };
}

/** Whether `el`'s name says `name`, and says it from a translate="no" element (not from an aria-label or alt, which
 *  go to the translation). */
export function namesKept(el: ANode, root: ANode, name: string): { ok: boolean; said: string } {
  const a = accessible(el, root);
  return { ok: a.name.includes(name) && a.kept.some((k) => k.includes(name)), said: a.name };
}
