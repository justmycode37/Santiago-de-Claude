// The first picture of the new look on a phone: the frame of the page Now as frame.ts draws it (the two lines, the title, the strip, the tabs), with nothing in it.
// The build writes it into the page (src/inline/still.ts), so that it is seen before the app runs; frame.ts takes it away. Nothing in it can be tapped or read out.
import { drawn } from './drawings.ts';
/** Without words: they are in the languages the app has itself, and put in as the page is read. */
export const stillHtml = () =>
  '<div class="look-shell look-still" aria-hidden="true" inert>' +
  `<div class="look-round look-glass look-menu-btn">${drawn('menu', 24)}</div>` +
  '<div class="look-page look-now"><div class="look-now-in"><h1></h1></div></div><div class="look-edge top"></div><div class="look-edge foot"></div>' +
  `<div class="look-tabs"><span class="look-pill"></span><div class="look-tab" aria-current="page">${drawn('now', 29)}${drawn('now-on', 29, 'on')}</div>` +
  (['map', 'explore'] as const).map((p) => `<div class="look-tab">${drawn(p, 29)}</div>`).join('') +
  '</div>' +
  `<div class="look-strip look-glass"><div class="look-strip-go">${drawn('pin', 26)}<span></span></div><div class="look-strip-from">${drawn('turn', 24)}</div></div></div>`;
/** [Now, Where to?] in a language, as src/translate.ts reads its file: what the new look says itself (`look:`) first. */
export const stillWords = (own: Record<string, string>) =>
  ['Now', 'Where to?'].map((k) => own[`look:${k}`] ?? own[k] ?? k);
