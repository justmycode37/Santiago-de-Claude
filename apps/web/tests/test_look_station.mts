// The 3D station view's colours in the new look: neutral but for petrol; the old look's are as they were.
//   node apps/web/tests/test_look_station.mts
import fs from 'node:fs';
import path from 'node:path';
import { STATION_COLOURS, neutral } from '../src/station3d-colours.ts';
import { ROOT, deepEq, eq, finish, group, test } from './test-util.mts';
const read = (f: string) => fs.readFileSync(path.join(ROOT, f), 'utf8'),
  isGrey = (n: number) => n >> 16 === (n & 255) && ((n >> 8) & 255) === (n & 255);

group('The 3D station');
test('neutral but for your way, you and your coach', () => {
  const petrol = ['route', 'routeCase', 'rim', 'start', 'end', 'you', 'zoneOff', 'holoOn', 'holoOff', 'youArea'];
  for (const c of [STATION_COLOURS.new.light, STATION_COLOURS.new.dark]) {
    deepEq(
      Object.entries(c)
        .filter(
          ([k, v]) =>
            !petrol.includes(k) && ![v].flatMap((x) => (typeof x === 'number' ? x : Object.values(x))).every(isGrey),
        )
        .map(([k]) => k),
      [],
    );
    deepEq(Object.keys(c).sort(), Object.keys(STATION_COLOURS.old.light).sort());
  }
  deepEq([STATION_COLOURS.new.light.route, STATION_COLOURS.new.dark.route], [0x176b87, 0x65b5ce]);
});
test('drawn surfaces lose their tint, and keep how bright and how clear they are', () => {
  deepEq(['#ffffff', '#000', 'rgba(40,36,30,0.30)', 'rgb(240,239,236)'].map(neutral), [
    'rgb(255,255,255)',
    'rgb(0,0,0)',
    'rgba(36,36,36,0.3)',
    'rgb(239,239,239)',
  ]);
  eq(neutral('red'), 'red');
});
test('the old look is as it was', () => {
  deepEq(
    [STATION_COLOURS.old.light, STATION_COLOURS.old.dark].map((c) => [
      c.bg,
      c.top,
      c.route,
      c.up,
      c.down,
      c.holo,
      c.you,
    ]),
    [
      [0xeef1f4, 0xe9e2d4, 0xffc928, 0x0f9d8a, 0xe07b00, 0x0a7fb5, 0x0a84ff],
      [0x101317, 0x5a554c, 0xffc928, 0x0f9d8a, 0xe07b00, 0x52d6ff, 0x0a84ff],
    ],
  );
  // In the style sheet every new rule is behind the switch
  const css = read('apps/web/styles/station-view.css'),
    own = css.slice(css.indexOf('/* The new look:')).replace(/\/\*[\s\S]*?\*\//g, '');
  deepEq(
    [...own.matchAll(/(?:^|\})\s*([^{}]+)\{/g)]
      .flatMap((m) => m[1].split(/,\s*(?=:root)/))
      .filter((s) => !s.trim().startsWith(':root[data-look]')),
    [],
  );
});
finish('look_station');
