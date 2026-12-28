// Which look the page has: the new one ("13", after the iPhone app) or the one before it ("old"). Imports nothing: src/inline/look.ts runs it before the page is drawn.
export const LOOK_13 = '13',
  LOOK_OLD = 'old';
/** What everyone has who never chose with ?look=… : the one line to change to go back to the old look for all (docs/look-13.md). */
export const DEFAULT_LOOK: string = LOOK_13;
/** `keep`: the choice storage gets (undefined leaves it as it is); `search`: the address without the switch, so that no shared link carries it. */
export function readLook(
  search: string,
  saved: string | null,
  standard = DEFAULT_LOOK,
): { on: boolean; keep?: string; search: string } {
  const known = (v?: string | null) => v === LOOK_13 || v === LOOK_OLD;
  const parts = search.replace(/^\?/, '').split('&'),
    asked = parts
      .filter((p) => p.startsWith('look='))
      .pop()
      ?.slice(5);
  if (!known(asked)) return { on: (known(saved) ? saved : standard) === LOOK_13, search };
  const rest = parts.filter((p) => p && !p.startsWith('look=')).join('&');
  return { on: asked === LOOK_13, keep: asked, search: rest && '?' + rest };
}
let is13: boolean | undefined,
  lost = false;
/** (Safari has an empty sheet for one that did not come, Chrome none.) */
const came = (l: HTMLLinkElement) => {
  try {
    return !!l.sheet?.cssRules.length;
  } catch {
    return false;
  }
};
/** The new look's stylesheets are all there. */
export const stylesCame = () =>
  [...(document.querySelectorAll?.<HTMLLinkElement>('link[rel="stylesheet"][href*="look-"]') ?? [])].every(came);
/** Whether the page has the new look. Without its stylesheets (they could not be loaded: src/inline/look-css.ts) it is the old one for this visit, whole, rather than half of the new. */
export function lookIs13(): boolean {
  if (is13 !== undefined) return is13;
  const root = typeof document === 'undefined' ? undefined : document.documentElement;
  is13 = root?.dataset?.look === LOOK_13;
  if (is13 && !stylesCame()) (is13 = false), (lost = true), delete root!.dataset.look;
  return is13;
}
/** The new look was to be shown, and its files are not there. */
export const lookLost = () => lost || document.documentElement.dataset.lookLost !== undefined;
/** `was`: what `look-vehicles` says, `on` when the new look switched them on itself; `shown`, `saved`: the settings, and whether there are any. */
export function vehiclesFor(
  look13: boolean,
  was: string | null,
  shown: boolean,
  saved: boolean,
): { keep?: string | null; show?: boolean } {
  if (look13) return was ? {} : saved || shown ? { keep: 'own' } : { keep: 'on', show: true };
  return was ? { keep: null, ...(was === 'on' && shown && { show: false }) } : {};
}
/** The layers (src/layers.ts) only one of the looks has. A tab, or what the Android app kept open, may hold them from before the look changed. */
export const LAYERS_OF_OLD = ['home'] as const;
export const LAYERS_OF_13 = [
  'page',
  'trip-away',
  'journey-map',
  'trip-map',
  'trip-menu',
  'now-menu',
  'look-menu',
  'look-layers',
  'look-card',
] as const;
