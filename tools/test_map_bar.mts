// Exercise the bar's real pointer handlers without a map, a network or a browser.
import assert from 'node:assert/strict';

class Button extends EventTarget {
  classes = new Set<string>();
  classList = {
    contains: (s: string) => this.classes.has(s),
    add: (s: string) => this.classes.add(s),
    remove: (...names: string[]) => names.forEach((s) => this.classes.delete(s)),
    toggle: (s: string, on: boolean) => on ? this.classes.add(s) : this.classes.delete(s),
  };
  style = { setProperty() {}, removeProperty() {} };
  attrs = new Map<string, string>();
  getAttribute(k: string) { return this.attrs.get(k); }
  setAttribute(k: string, v: string) { this.attrs.set(k, v); }
  querySelector() { return new Button(); }
  getBoundingClientRect() { return { left: 20, width: 300 }; }
  setPointerCapture() {}
  click() { this.send('click', 0, 0, 0); }
  send(type: string, x = 0, y = 0, detail = 1, pointerType = 'mouse') {
    this.dispatchEvent(Object.assign(new Event(type), { pointerId: 1, pointerType, isPrimary: true, button: 0, clientX: x, clientY: y, detail }));
  }
}
const body = new Button(), menu = new Button(), barSatellite = new Button(), menuBtn = new Button(), settingsBtn = new Button();
const settingsPage = new Button(), mapTopics = new Button(), topic = new Button(), manage = new Button();
const buttons = { menu, barSatellite, menuBtn, settingsBtn, settingsPage, mapTopics };
Object.assign(globalThis, { document: {
  body, getElementById: (id: keyof typeof buttons) => buttons[id],
  elementFromPoint: (x: number, y: number) => ({ closest: () => y > -50 ? null : x > 240 && y < -130 ? manage : topic }),
} });
const { startMapBar, showBarView } = await import('../src/app/map-bar.ts');
const choices: string[] = [];
let preview: string | null = null, clicks = 0;
let dismissals = 0, changes = 0, opened = 0;
topic.addEventListener('click', () => changes++);
manage.addEventListener('click', () => opened++);
startMapBar({
  dismissTopics: () => dismissals++,
  preview: (view) => { preview = view; },
  select: (target) => {
    choices.push(target);
    settingsPage.classList.toggle('open', target === 'settings');
    if (target !== 'settings' && target !== 'topics') showBarView(target === 'satellite');
  },
});
menuBtn.addEventListener('click', () => clicks++);
settingsBtn.addEventListener('click', () => clicks++);
body.classList.add('map-bar');
showBarView(false);

function drag(tab: Button, dx: number, dy = 0, cancel = false) {
  const before = choices.length;
  const x = tab === barSatellite ? 70 : tab === menuBtn ? 170 : 270;
  tab.send('pointerdown', x);
  tab.send('pointermove', x + dx, dy);
  assert.equal(choices.length, before, 'a preview cannot commit');
  tab.send(cancel ? 'pointercancel' : 'pointerup', x + dx, dy);
  if (!cancel) tab.send('click'); // the browser also delivers a click to the captured button
  assert.ok(!menu.classes.has('dragging'));
  assert.ok(!menu.classes.has('pulling'));
  assert.ok(!settingsPage.classes.has('bar-preview'));
  assert.equal(preview, null);
}
menuBtn.send('pointerdown', 170);
menuBtn.send('pointermove', 70);
assert.equal(preview, 'satellite');
menuBtn.send('pointermove', 160);
assert.equal(preview, 'map');
assert.ok(menuBtn.classes.has('selected'));
menuBtn.send('pointerup', 170);
menuBtn.send('click');
assert.deepEqual(choices, ['map'], 'left and back ends on Maps');
drag(menuBtn, -64);
assert.equal(barSatellite.getAttribute('aria-pressed'), 'true');
drag(barSatellite, 64);
assert.equal(barSatellite.getAttribute('aria-pressed'), 'false');
drag(menuBtn, 64);
assert.ok(settingsBtn.classes.has('selected'));
drag(settingsBtn, -190);
drag(barSatellite, 210);
drag(settingsBtn, -95);
assert.deepEqual(choices, ['map', 'satellite', 'map', 'settings', 'satellite', 'settings', 'map']);
drag(menuBtn, 2, -55);
assert.equal(choices.at(-1), 'topics');
drag(menuBtn, 3, -16);
drag(menuBtn, 35, 60);
drag(menuBtn, -64, 0, true);
drag(menuBtn, 95, 0, true);
assert.equal(choices.length, 8);
assert.equal(clicks, 0, 'a swipe cannot also open Maps or Settings');
assert.ok(menuBtn.classes.has('selected'), 'cancelled gestures restore the highlight');
barSatellite.send('click', 0, 0, 0); // keyboard
assert.equal(choices.at(-1), 'satellite');
drag(menuBtn, 2);
drag(settingsBtn, 0);
assert.equal(clicks, 2, 'taps still reach both buttons');
settingsBtn.send('pointerdown', 270, 0, 1, 'touch');
settingsBtn.send('pointerup', 270, 0, 1, 'touch');
assert.equal(clicks, 3, 'a touch tap activates on release even without a compatibility click');
settingsBtn.send('click');
assert.equal(clicks, 3, 'the following compatibility click does not trigger it twice');
const hold = async () => {
  menuBtn.send('pointerdown', 170);
  await new Promise(resolve => setTimeout(resolve, 330));
  assert.ok(menu.classes.has('pulling'));
};
await hold();
menuBtn.send('pointermove', 170, -80);
assert.ok(topic.classes.has('aimed'));
menuBtn.send('pointerup', 170, -80);
menuBtn.send('click');
assert.equal(changes, 1);
assert.equal(clicks, 3, 'a hold does not reopen the pin');
assert.ok(!topic.classes.has('aimed'));
await hold();
menuBtn.send('pointermove', 170, -80);
menuBtn.send('pointerup', 250, -150);
assert.equal(opened, 1, 'lift over the Add-ons shortcut opens it');
await hold();
menuBtn.send('pointermove', 170, -80);
menuBtn.send('pointerup', 170, 0);
await hold();
menuBtn.send('pointermove', 170, -80);
menuBtn.send('pointercancel');
assert.equal(changes, 1, 'dragging back and cancelling do not change a layer');
assert.equal(dismissals, 4);
assert.ok(!menu.classes.has('pulling'));
await hold();
menuBtn.send('pointermove', 187, -9);
menuBtn.send('pointermove', 229, -35);
menuBtn.send('pointerup', 285, -73);
assert.equal(changes, 2, 'a diagonal drag onto the bottom switch reaches the switch, not Settings');
assert.ok(!settingsPage.classes.has('open'));
console.log('Map bar swipes, holds, cancellation, taps and keyboard passed');
