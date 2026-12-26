// Which look the page has: the new one ("13") only when asked for with ?look=13, until ?look=old. Imports nothing: src/inline/look.ts runs it before the page is drawn.
export const LOOK_13 = '13';
/** `keep`: what storage gets ('' removes it, undefined leaves it); `search`: the address without the switch, so that no shared link carries it. */
export function readLook(search: string, saved: string | null): { on: boolean; keep?: string; search: string } {
  const parts = search.replace(/^\?/, '').split('&'), asked = parts.filter((p) => p.startsWith('look=')).pop()?.slice(5);
  if (asked !== LOOK_13 && asked !== 'old') return { on: saved === LOOK_13, search };
  const rest = parts.filter((p) => p && !p.startsWith('look=')).join('&');
  return { on: asked === LOOK_13, keep: asked === LOOK_13 ? LOOK_13 : '', search: rest && '?' + rest };
}
export const lookIs13 = () => typeof document !== 'undefined' && document.documentElement?.dataset?.look === LOOK_13;
