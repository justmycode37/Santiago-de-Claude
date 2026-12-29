// The new look's frame does not load (a poor connection, an update): the page says so until it does.
//   node apps/web/tests/test_look_start.mts
import { failed } from '../src/shell/failed.ts';
import type { BootHandle } from '../src/shell/boot-now.ts';
import { LoadError } from '../src/lazy.ts';
import { deepEq, eq, finish, group, loadMod, test, tick } from './test-util.mts';
class El {
  kids: El[] = [];
  text = '';
  click?: () => void;
  inert = false;
  removed = false;
  setAttribute() {}
  append(child: El | string) {
    if (typeof child === 'string') this.text += child;
    else this.kids.push(child);
  }
  addEventListener(type: string, run: () => void) {
    if (type === 'click') this.click = run;
  }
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
const page = [new El(), Object.assign(new El(), { inert: true })],
  shown: El[] = [],
  still = new El(),
  heard = new Map<string, () => void>();
Object.assign(globalThis, {
  HTMLElement: El,
  document: {
    createElement: () => new El(),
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
// Keep the browser frame and its dependencies outside this Node test's TypeScript program.
const { startFrame } = (await loadMod('../shell/start.ts')) as {
  startFrame(boot: BootHandle | null, run: () => Promise<void>, reload: () => void): Promise<void>;
};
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
let consumed = 0;
const boot = {
  consume() {
    consumed++;
    return { scrollTop: 0, page: 'now' as const, intent: null };
  },
};
await startFrame(boot, run, () => {
  reloads++;
});
const [box] = shown,
  button = () => box.kids[0].kids[1];
const first = { shown: shown.length, focus: focused === button(), inert: page.map((p) => p.inert) };
button().click!();
button().click!();
await tick();
const second = { asked, shown: shown.length, there: !box.removed, still: !still.removed };
heard.get('online')!();
await tick();
test('the message stays until the frame is there: its button asks again, once at a time, and so does the network coming back', () => {
  eq(consumed, 1);
  eq(button().text, 'Try again');
  deepEq(first, { shown: 1, focus: true, inert: [true, true] });
  deepEq(second, { asked: 2, shown: 1, there: true, still: false });
  deepEq(
    { asked, gone: box.removed, inert: page.map((p) => p.inert), listens: heard.size, reloads },
    { asked: 3, gone: true, inert: [false, true], listens: 0, reloads: 0 },
  );
});
shown.length = asked = 0;
answers[0] = new LoadError('x', 'updated');
await startFrame(null, run, () => {
  reloads++;
});
shown[0].kids[0].kids[1].click!();
test('after an update its button loads the page anew', () => deepEq([asked, reloads], [1, 1]));

finish('look start');
