// The new look's frame does not load (a poor connection, an update): the page says so until it does.
//   node --experimental-test-module-mocks apps/web/tests/test_look_start.mts
import { mock } from 'node:test';
import { LoadError } from '../src/lazy.ts';
import { deepEq, eq, finish, group, test } from './test-util.mts';
class El {
  cls = '';
  kids: El[] = [];
  text = '';
  click?: () => void;
  inert = false;
  removed = false;
  setAttribute() {}
  focus() {
    focused = this;
  }
  remove() {
    this.removed = true;
  }
  replaceChildren(...k: El[]) {
    this.kids = k;
  }
}
let focused: El | null = null;
const make = (cls: string | null | undefined, kids: unknown[]) =>
  Object.assign(new El(), {
    cls: cls ?? '',
    kids: kids.filter((k) => k instanceof El),
    text: kids.filter((k) => typeof k === 'string').join(''),
  });
mock.module(new URL('../src/app/sheet.ts', import.meta.url).href, {
  namedExports: {
    h: (_t: string, cls: string | null, ...kids: unknown[]) => make(cls, kids),
    kBtn: (cls: string, _l: null, click: () => void, ...kids: unknown[]) => Object.assign(make(cls, kids), { click }),
  },
});
const page = [new El(), Object.assign(new El(), { inert: true })],
  shown: El[] = [],
  still = new El(),
  heard = new Map<string, () => void>();
Object.assign(globalThis, {
  HTMLElement: El,
  document: {
    querySelector: (q: string) => (q === '.look-still' ? still : null),
    body: {
      get children() {
        return page;
      },
      append: (el: El) => shown.push(el),
    },
  },
  addEventListener: (t: string, f: () => void) => heard.set(t, f),
  removeEventListener: (t: string) => heard.delete(t),
});
interface Start {
  failed(e: unknown): { text: string; button: string; reload: boolean };
  startFrame(run: () => Promise<void>, reload: () => void): Promise<void>;
}
const { failed, startFrame } = (await import(new URL('../src/shell/start.ts', import.meta.url).href)) as Start;
const settle = () => new Promise((r) => setTimeout(r, 0));
console.warn = () => {};

group('The frame does not load');
test('it says what helps: asking again, or the page anew', () => {
  const of = (f: 'offline' | 'updated' | 'stuck') => {
    const s = failed(new LoadError('x', f));
    return [s.button, s.reload];
  };
  deepEq(
    [of('offline'), of('updated'), of('stuck')],
    [
      ['Try again', false],
      ['Reload', true],
      ['Reload', true],
    ],
  );
  eq(failed(new Error('it broke')).reload, true);
});
const answers: unknown[] = [new LoadError('x', 'offline'), new LoadError('x', 'offline'), null];
let asked = 0,
  reloads = 0;
const run = () => {
  const e = answers[asked++];
  return e ? Promise.reject(e) : Promise.resolve();
};
await startFrame(run, () => {
  reloads++;
});
const [box] = shown,
  button = () => box.kids[0].kids[1];
const first = { shown: shown.length, focus: focused === button(), inert: page.map((p) => p.inert) };
button().click!();
button().click!();
await settle();
const second = { asked, shown: shown.length, there: !box.removed, still: !still.removed };
heard.get('online')!();
await settle();
test('the message stays until the frame is there: its button asks again, once at a time, and so does the network coming back', () => {
  deepEq(first, { shown: 1, focus: true, inert: [true, true] });
  deepEq(second, { asked: 2, shown: 1, there: true, still: false });
  deepEq(
    { asked, gone: box.removed, inert: page.map((p) => p.inert), listens: heard.size, reloads },
    { asked: 3, gone: true, inert: [false, true], listens: 0, reloads: 0 },
  );
});
shown.length = asked = 0;
answers[0] = new LoadError('x', 'updated');
await startFrame(run, () => {
  reloads++;
});
shown[0].kids[0].kids[1].click!();
test('after an update its button loads the page anew', () => deepEq([asked, reloads], [1, 1]));

finish('look start');
