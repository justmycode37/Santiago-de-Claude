import { h, kBtn } from '../dom.ts';
import { swissDate, swissHm } from '../swiss-time.ts';
import type { Snapshot } from '../trip-snapshot.ts';

let current: HTMLDialogElement | undefined;
export function dismissSnapshot() {
  current?.remove();
  current = undefined;
}

/** The sender's timetable is available immediately. Live planning starts only on request. */
export function showSnapshot({ schedule: s, trip }: Snapshot, plan: () => void, close: () => void) {
  dismissSnapshot();
  const date = swissDate(s.dep * 1000);
  const when = (t: number) =>
    [swissDate(t * 1000) === date ? '' : swissDate(t * 1000), swissHm(t * 1000)].filter(Boolean).join(' ');
  const stop = (t: number, p: (typeof s.rides)[number]['from']) =>
    h(
      'div',
      'snapshot-call',
      h('time', null, when(t)),
      h('span', null, p.name),
      p.platform && h('b', null, p.platform),
    );
  const heading = h('h2', null, s.from, ' → ', s.to);
  heading.id = 'snapshot-heading';
  const dialog = h(
    'dialog',
    'trip-snapshot',
    heading,
    h('p', null, date, ' · ', when(s.dep), ' – ', when(s.arr)),
    h('small', null, 'Timetable only, no live data'),
  );
  dialog.setAttribute('aria-labelledby', heading.id);
  s.via.forEach((name, i) => {
    const stay = trip.via[i].stay;
    dialog.append(h('p', null, 'Via ', name, stay ? ' · ' + Math.round(stay / 60) + ' min' : ''));
  });
  for (let i = 0; i <= s.rides.length; i++) {
    for (const w of s.walks) {
      if (w.after === i && (w.seconds || w.metres || !s.rides.length))
        dialog.append(h('p', 'snapshot-walk', 'On foot', ' · ', Math.ceil(w.seconds / 60), ' min · ', w.metres, ' m'));
    }
    const r = s.rides[i];
    if (r)
      dialog.append(
        h(
          'section',
          null,
          h(
            'p',
            null,
            h('strong', null, r.line),
            r.towards && ' → ' + r.towards,
            r.stay && h('span', null, ' · ', 'Stay on board'),
          ),
          stop(r.dep, r.from),
          stop(r.arr, r.to),
        ),
      );
  }
  const done = (action: () => void) => {
    if (current !== dialog) return;
    dismissSnapshot();
    action();
  };
  dialog.append(
    h(
      'footer',
      null,
      kBtn('', null, () => done(close), 'Close'),
      kBtn('', null, () => done(plan), 'Show journey'),
    ),
  );
  dialog.oncancel = (e) => {
    e.preventDefault();
    done(close);
  };
  current = dialog;
  document.body.append(dialog);
  dialog.showModal();
}
