// The page may not know the position any more: what would open the map there again goes, also when the permission was taken back while the page was
// closed. Used before anything reads it (src/inline/early.ts, src/main.ts), so it imports next to nothing. The tiles are the worker's (src/app/map-keep.ts).
import { LAST_LOCATION, MAP_GRANTED, MAP_PICTURE } from './storage-names.ts';

const WAIT_MS = 500;
const read = (name: string) => {
  try {
    return localStorage.getItem(name);
  } catch {
    return null;
  }
};
let gone = 0;
/** How often something was there to forget: what was begun before is of the place too. */
export const placesForgotten = () => gone;

/** The browser says that the page may know the position: when it says so no more, that was taken back. */
export function noteGranted() {
  try {
    localStorage.setItem(MAP_GRANTED, '1');
  } catch {}
}
/** Everybody who keeps something of the place has been told. */
export function noteForgotten() {
  try {
    localStorage.removeItem(MAP_GRANTED);
  } catch {}
}
/** (never asked, or asked anew each time, it is not taken back: the answer comes) */
export const wasTaken = (state: string | undefined) =>
  state === 'denied' || (state === 'prompt' && read(MAP_GRANTED) !== null);

export function forgetPlace() {
  if ([LAST_LOCATION, MAP_PICTURE].some((name) => read(name) !== null)) gone++;
  try {
    for (const name of [LAST_LOCATION, MAP_PICTURE]) localStorage.removeItem(name);
  } catch {}
  document.getElementById?.('mapPicture')?.remove();
}

let settled: Promise<void> | undefined;
/** Afterwards the last place is one that the page may know, or none is kept. */
export const placeSettled = () =>
  (settled ??= (async () => {
    if (read(LAST_LOCATION) === null && read(MAP_PICTURE) === null) return;
    try {
      const status = await Promise.race([
        navigator.permissions?.query({ name: 'geolocation' }),
        new Promise<undefined>((done) => setTimeout(done, WAIT_MS)),
      ]);
      if (wasTaken(status?.state)) forgetPlace();
    } catch {
      /* Some browsers expose geolocation without a Permissions API. */
    }
  })());
