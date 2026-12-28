// Something Explore suggests, opened: its photo at the head, then what one has to know, the way on to everything else, and "Directions", which plans the very journey
// that was promised. For a ski area "Plan a ski day" too, which finds its own times.
import { h, kBtn } from '../app/sheet.ts';
import { icon, type IconName } from '../shell/icons.ts';
import type { Data } from './data.ts';
import { HIKES_BY, PLACES_BY } from './list.ts';
import { openMore, openSkiDay, plan } from './open.ts';
import { creditOf, isExample, pageOf, type Pick } from './photos.ts';
import { fitName, named, nodes, Poster, photoArea, softEnd, symbolKind, wordsOf } from './poster.ts';
import { isGone, keyOf, otherDay, takes, withoutTime, type Kind, type Suggestion } from './rules.ts';
import { dayWord, facts, plainText, promise, stretch, way } from './words.ts';
const MORE: Record<Kind, [string, IconName]> = {
  ski: ['Lifts and runs on the map', 'map'],
  bike: ['Trails on the map', 'map'],
  hike: ['The hike on the map', 'map'],
  event: ['All about the event', 'calendar'],
  trip: ['All about this place', 'pin'],
};
export function ideaScreen(
  s: Suggestion,
  o: { data: Data; pick: Pick | undefined; now: () => number; back: () => void },
): { el: HTMLElement; focus: () => void; tick: () => void } {
  const { data, pick } = o,
    words = h(
      'div',
      'ex-words',
      ...wordsOf(s, pick, data, o.now(), { hasPromise: false }).filter((w) => !w.matches('.ex-example')),
    ),
    poster = new Poster(words),
    soft = softEnd();
  poster.onHaze = () => soft.style.setProperty('--haze', poster.haze ?? 'var(--l-page)');
  poster.show(pick?.photo ?? null, pick?.tone ?? null, {
    sizes: '100vw',
    isWide: true,
    isFirst: true,
    kind: symbolKind(s),
  });
  words.querySelector('.ex-name')?.setAttribute('role', 'heading');
  words.querySelector('.ex-name')?.setAttribute('aria-level', '1');
  const back = kBtn('ex-back', 'Back', o.back, icon('back', 24)),
    when = h('div', 'ex-when'),
    [more, ic] = MORE[s.kind],
    from = stretch(s, data),
    photo = pick?.photo;
  const credit =
    photo &&
    Object.assign(
      h(
        'a',
        'ex-credit',
        h('span', null, isExample(pick) ? 'Example photo: ' : 'Photo: '),
        named(h('span', null, creditOf(photo))),
      ),
      { href: pageOf(photo), target: '_blank', rel: 'noopener noreferrer' },
    );
  const line = facts(s, o.now()),
    tick = () => {
      const now = o.now(),
        t = isGone(s.travel, now) ? withoutTime(s.travel!) : s.travel,
        p = promise({ ...s, travel: t }, now),
        day = otherDay(s, now),
        by = takes(t);
      const word = day === null || !p?.leave ? null : dayWord(day, now);
      when.replaceChildren(
        ...(p
          ? [
              h(
                'h2',
                null,
                word && h('span', null, word[0].toUpperCase() + word.slice(1)),
                word && ', ',
                h('span', null, word && p.leave ? p.leave[0].toLowerCase() + p.leave.slice(1) : (p.leave ?? p.there)),
              ),
            ]
          : []),
        ...(p?.leave && by ? [h('p', null, way(by.minutes, by.by))] : []),
        ...(plainText(line) ? [h('p', null, ...nodes(line))] : []),
        ...(from ? [h('p', null, named(h('span', null, from)))] : []),
      );
    };
  const actions = h(
    'div',
    'ex-actions',
    kBtn('ex-go', null, () => plan(s, data), icon('turn', 22), h('span', null, 'Directions')),
    s.kind === 'ski'
      ? kBtn(
          'ex-second',
          null,
          () => void openSkiDay(keyOf(s), otherDay(s, o.now())),
          h('span', null, 'Plan a ski day'),
        )
      : null,
  );
  const el = h(
    'section',
    'ex-idea',
    h('div', 'ex-hero', photoArea(), poster.el, words, soft, back),
    h(
      'div',
      'ex-about',
      credit,
      when,
      kBtn('ex-more-row', null, () => openMore(s, data), icon(ic, 24), h('span', null, more), icon('right', 18)),
      actions,
      s.kind === 'event' ? null : h('p', 'ex-by', s.kind === 'hike' ? HIKES_BY : PLACES_BY),
    ),
  );
  tick();
  return { el, focus: () => (fitName(el), back.focus({ preventScroll: true })), tick };
}
