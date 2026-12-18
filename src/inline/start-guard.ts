// A page that cannot start says so, instead of a search card and buttons over an empty map: without WebGL 2 (MapLibre
// throws as the map is made), or when the start-up throws before main.ts has finished (it then sets data-started on
// <html>). After that this script stays silent. The words are in src/start-failure.ts; the look is `.start-failure`
// in index.html. The message goes on <html>, over everything (the page's own elements stay unused behind it).
import { MESSAGES, failureFor, messageLanguage } from '../start-failure.ts';
import type { Failure } from '../start-failure.ts';
import { LANGUAGE } from '../storage-names.ts';

(function () {
  const root = document.documentElement;
  let shown: Failure | null = null;

  const webgl2 = (() => {
    try { return !!document.createElement('canvas').getContext('webgl2'); } catch (e) { return false; }
  })();

  const show = (failure: Failure) => {
    shown = failure;
    let saved: string | null = null;
    try { saved = localStorage.getItem(LANGUAGE); } catch (e) {}
    const lang = messageLanguage(saved, navigator.languages?.length ? navigator.languages : navigator.language);
    const text = MESSAGES[failure][lang];
    const box = document.createElement('div');
    box.className = 'start-failure';
    box.setAttribute('role', 'alert');
    box.lang = lang;
    const card = document.createElement('div');
    const title = document.createElement('h1');
    title.textContent = text.title;
    const hint = document.createElement('p');
    hint.textContent = text.hint;
    card.append(title, hint);
    if (text.reload) {
      const button = document.createElement('button');
      button.type = 'button';
      button.textContent = text.reload;
      button.addEventListener('click', () => location.reload());
      card.append(button);
    }
    box.append(card);
    root.append(box);
    if (failure === 'no-webgl') root.setAttribute('data-no-webgl', ''); // the app behind it is hidden (CSS)
  };

  const state = () => ({ webgl2, started: root.hasAttribute('data-started'), shown });
  const react = (event: 'load' | 'error') => { const f = failureFor(state(), event); if (f) show(f); };

  react('load');
  window.addEventListener('error', () => react('error'));
  window.addEventListener('unhandledrejection', () => react('error'));
})();
