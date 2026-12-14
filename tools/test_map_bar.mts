// Exercise the bar's real pointer handlers without a map, a network or a browser.
import assert from 'node:assert/strict';

class Button extends EventTarget {
  classes = new Set<string>();
  classList = {
    contains: (s: string) => this.classes.has(s),
    add: (s: string) => this.classes.add(s),
    remove: (s: string) => this.classes.delete(s),
    toggle: (s: string, on: boolean) => on ? this.classes.add(s) : this.classes.delete(s),
  };
  style = { setProperty() {} };
  attrs = new Map<string, string>();
  getAttribute(k: string) { return this.attrs.get(k); }
  setAttribute(k: string, v: string) { this.attrs.set(k, v); }
  querySelector() { return new Button(); }
  getBoundingClientRect() { return { width: 100 }; }
  setPointerCapture() {}
  send(type: string, x = 0, y = 0, detail = 1) {
    this.dispatchEvent(Object.assign(new Event(type), { pointerId: 1, isPrimary: true, button: 0, clientX: x, clientY: y, detail }));
  }
}
const body = new Button(), menu = new Button(), barSatellite = new Button(), menuBtn = new Button(), settingsBtn = new Button();
const buttons = { menu, barSatellite, menuBtn, settingsBtn };
Object.assign(globalThis, { document: { body, getElementById: (id: keyof typeof buttons) => buttons[id] } });
const { startMapBar, showBarView } = await import('../src/app/map-bar.ts');
let toggles = 0, clicks = 0;
startMapBar(() => showBarView(++toggles % 2 === 1));
menuBtn.addEventListener('click', () => clicks++);
settingsBtn.addEventListener('click', () => clicks++);
body.classList.add('map-bar');
showBarView(false);

function drag(tab: Button, dx: number, dy = 0, cancel = false) {
  const before = toggles;
  tab.send('pointerdown');
  tab.send('pointermove', dx, dy);
  assert.equal(toggles, before, 'no style load during a drag');
  tab.send(cancel ? 'pointercancel' : 'pointerup', dx, dy);
  if (!cancel) tab.send('click'); // the browser also delivers a click to the captured button
  assert.ok(!menu.classes.has('dragging'));
}
drag(menuBtn, -64);
assert.equal(barSatellite.getAttribute('aria-pressed'), 'true');
drag(barSatellite, 64);
assert.equal(barSatellite.getAttribute('aria-pressed'), 'false');
drag(menuBtn, 64);
assert.equal(toggles, 3);
drag(menuBtn, -12);
drag(menuBtn, 35, 60);
drag(menuBtn, -64, 0, true);
drag(settingsBtn, -64);
assert.equal(toggles, 3);
assert.equal(clicks, 0, 'a swipe cannot also open Maps or Settings');
assert.ok(barSatellite.classes.has('selected'), 'cancelled gestures restore the highlight');
barSatellite.send('click', 0, 0, 0); // keyboard
assert.equal(toggles, 4);
drag(menuBtn, 2);
drag(settingsBtn, 0);
assert.equal(clicks, 2, 'taps still reach both buttons');
console.log('Map bar swipes, cancellation, taps and keyboard passed');
