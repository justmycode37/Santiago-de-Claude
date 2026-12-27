// Starts the new look's frame. Without it there is only a map: if it does not come, the page says so until it does. (In the page's own part, with the
// look of src/inline/start-guard.ts's message in index.html, so that it needs no other file.)
import { h, kBtn } from '../app/sheet.ts';
import { LoadError, load } from '../lazy.ts';
/** What it says, and what its button does: ask again, or (an update took the file away, the browser keeps the failed answer, it broke) the page anew. */
export function failed(e: unknown): { text: string; button: string; reload: boolean } {
  const why = e instanceof LoadError ? e.failure : 'stuck', reload = why !== 'offline';
  return {
    text: why === 'updated' ? 'A newer version of the app is there. Reload the page to use it.' : 'The page could not be loaded. Check the connection and try again.',
    button: reload ? 'Reload' : 'Try again', reload,
  };
}
import type { BootHandle } from './boot-now.ts';
let pendingBoot: BootHandle | null = null;
export const setBootHandle = (b: BootHandle | null) => { pendingBoot = b; };
const frame = () => load(import.meta.url, () => import('./frame.ts')).then(async (m) => {
  if (m.needsImmediateTrip()) await m.preloadTrip();
  const b = pendingBoot;
  pendingBoot = null;
  m.start(b);
});
export function startFrame(run: () => Promise<void> = frame, reload = () => location.reload()): Promise<void> {
  let box: HTMLElement | null = null, behind: HTMLElement[] = [], busy = false;
  const gone = () => {
    removeEventListener('online', again);
    behind.forEach((el) => { el.inert = false; });
    box?.remove();
    [box, behind] = [null, []];
  };
  const tell = (e: unknown) => {
    console.warn('The new look did not start', e);
    const say = failed(e), first = !box;
    document.querySelector('.look-still')?.remove();
    box ??= h('div', 'start-failure');
    box.setAttribute('role', 'alert');
    const button = kBtn('', null, say.reload ? reload : again, say.button);
    box.replaceChildren(h('div', null, h('p', null, say.text), button));
    if (!first) return void button.focus();
    behind = [...document.body.children].filter((el): el is HTMLElement => el instanceof HTMLElement && !el.inert);
    behind.forEach((el) => { el.inert = true; });
    document.body.append(box);
    addEventListener('online', again);
    button.focus();
  };
  const go = () => run().then(gone, tell);
  function again() {
    if (busy) return;
    busy = true;
    void go().finally(() => { busy = false; });
  }
  return go();
}
