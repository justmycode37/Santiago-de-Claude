// The screen round the 3D station in the new look (what is drawn in it is the map engine's: engine/rust/crates/map/src/viewer/tests.rs).
//   node apps/web/tests/test_look_station.mts
import fs from 'node:fs';
import path from 'node:path';
import { ROOT, deepEq, finish, group, test } from './test-util.mts';

group('The 3D station');
test('a selector using the new palette opts in, even if the style sheet is reorganised', () => {
  const css = fs
    .readFileSync(path.join(ROOT, 'apps/web/styles/station-view.css'), 'utf8')
    .replace(/\/\*[\s\S]*?\*\//g, '');
  deepEq(
    [...css.matchAll(/([^{}]+)\{[^{}]*var\(--l-[^{}]*\}/g)]
      .flatMap((m) => m[1].split(/,(?![^(]*\))/))
      .filter((s) => !s.trim().startsWith(':root[data-look]')),
    [],
  );
});
finish('look_station');
