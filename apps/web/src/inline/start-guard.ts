// A page that cannot start says so, instead of a search card and buttons over an empty map: in a browser too old to
// read the page's script (Safari before 16.4), without WebGL 2 (MapLibre throws as the map is made), or when the page's script has not finished its start-up by DOMContentLoaded (main.ts
// then sets data-started on <html>; a module runs before that event, and a slow download only delays it): it threw,
// or it did not load and src/inline/updated.ts could not bring it with a reload (it calls startGaveUp() then). Errors
// as such are not listened to: an extension's or a cross-origin script's would show the message over a working page.
// The words are in src/start-failure.ts (with when to show which: failureFor()); the look is `.start-failure` in
// index.html. The message goes on <html>, over everything; the page's own <body> is hidden behind it.
// The build writes this script in ES2015 (scripts/build.mts), so that such a browser can read it.
import { MESSAGES, failureFor, messageLanguage } from '../start-failure.ts';
import type { Failure, StartEvent } from '../start-failure.ts';
import { LANGUAGE } from '../storage-names.ts';

(function () {
  const root = document.documentElement;
  let shown: Failure | null = null;

  // What our code and MapLibre are written with, and Safari reads only from 16.4: lookbehind in a regular expression, and
  // static blocks in a class. A page that may not make code from text (a Content-Security-Policy) throws an EvalError
  // instead, which says nothing about the browser: only a SyntaxError does.
  const modern = (() => {
    try {
      return new RegExp('(?<=a)b').test('ab') && !!new Function('class A { static {} }');
    } catch (e) {
      return !(e instanceof SyntaxError);
    }
  })();

  const probe = () => {
    try {
      const canvas = document.createElement('canvas');
      canvas.width = canvas.height = 1;
      const gl = canvas.getContext('webgl2');
      // (the browser has only a few contexts at a time: this one is given back at once, as src/station-view.ts does)
      gl?.getExtension('WEBGL_lose_context')?.loseContext();
      return !!gl;
    } catch (e) {
      return false;
    }
  };
  // Making a context waits for the graphics process, some 80-150 ms in which nothing is painted.
  // Probe only if start-up did not finish (a browser without WebGL 2 fails to start and gets 'no-webgl').
  let webgl2 = true;

  const show = (failure: Failure) => {
    shown = failure;
    let saved: string | null = null;
    try {
      saved = localStorage.getItem(LANGUAGE);
    } catch (e) {}
    const lang = messageLanguage(saved, navigator.languages?.length ? navigator.languages : navigator.language);
    const text = MESSAGES[failure][lang];
    const box = document.createElement('div');
    box.className = 'start-failure';
    box.setAttribute('role', 'alert');
    box.lang = lang;
    const card = document.createElement('div');
    const title = document.createElement('h1');
    title.textContent = text.title;
    title.tabIndex = -1;
    const hint = document.createElement('p');
    hint.textContent = text.hint;
    card.append(title, hint);
    let button: HTMLButtonElement | null = null;
    if (text.reload) {
      button = document.createElement('button');
      button.type = 'button';
      button.textContent = text.reload;
      button.addEventListener('click', () => location.reload());
      card.append(button);
    }
    box.append(card);
    root.append(box);
    // the app behind it is hidden (CSS), also from a screen reader and the keyboard; early.ts leaves out its work then
    root.setAttribute('data-start-failure', failure);
    try {
      (button ?? title).focus();
    } catch (e) {}
  };

  const begun = () => root.hasAttribute('data-started') || root.hasAttribute('data-starting');
  const react = (event: StartEvent) => {
    if (event !== 'load' && !begun()) webgl2 = probe();
    const f = failureFor(
      { modern, webgl2, started: begun(), recovering: root.hasAttribute('data-recovering'), shown },
      event,
    );
    if (f) show(f);
  };

  react('load');
  if (document.readyState === 'loading')
    document.addEventListener('DOMContentLoaded', () => react('ready'), { once: true });
  else react('ready');
  window.startGaveUp = () => react('gave-up');
})();
