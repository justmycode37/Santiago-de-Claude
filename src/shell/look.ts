// Which look the page has: the new one ("13") only when asked for with ?look=13, until ?look=old. Imports nothing: src/inline/look.ts runs it before the page is drawn.
export const LOOK_13 = '13';
/** `keep`: what storage gets ('' removes it, undefined leaves it); `search`: the address without the switch, so that no shared link carries it. */
export function readLook(search: string, saved: string | null): { on: boolean; keep?: string; search: string } {
  const parts = search.replace(/^\?/, '').split('&'), asked = parts.filter((p) => p.startsWith('look=')).pop()?.slice(5);
  if (asked !== LOOK_13 && asked !== 'old') return { on: saved === LOOK_13, search };
  const rest = parts.filter((p) => p && !p.startsWith('look=')).join('&');
  return { on: asked === LOOK_13, keep: asked === LOOK_13 ? LOOK_13 : '', search: rest && '?' + rest };
}
let is13: boolean | undefined;
/** (Safari has an empty sheet for one that did not come, Chrome none.) */
const came = (l: HTMLLinkElement) => { try { return !!l.sheet?.cssRules.length; } catch { return false; } };
/** Whether the page has the new look. Without its stylesheets (they could not be loaded: src/inline/look-css.ts) it is the old one for this visit, whole, rather than half of the new. */
export function lookIs13(): boolean {
  if (is13 !== undefined) return is13;
  const root = typeof document === 'undefined' ? undefined : document.documentElement;
  is13 = root?.dataset?.look === LOOK_13;
  if (is13 && [...document.querySelectorAll?.<HTMLLinkElement>('link[rel="stylesheet"][href*="look-"]') ?? []].some((l) => !came(l))) ((is13 = false), delete root!.dataset.look);
  return is13;
}
