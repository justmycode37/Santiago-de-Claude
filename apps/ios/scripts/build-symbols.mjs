// Draws the app's own symbols into the asset catalogue: a house with round corners and a round door, outline and filled, as SF Symbols
// templates. So it has the weights of the system's symbols, grows with the text and turns into another as they do. Three weights are
// drawn, with the same points in each; the system works out those between them.
//   node apps/ios/scripts/build-symbols.mjs
import { mkdirSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const out = fileURLToPath(new URL('../Santiago/Resources/Assets.xcassets/', import.meta.url));
const cap = 625.541,
  base = 696; // the template's lines for the small size
// the drawing is 24 × 24 with its middle at (12, 12); `line` is the thickness of its lines there
const scale = 4.45,
  middle = (cap + base) / 2;
const weights = {
  Ultralight: { x: 559.711, line: 0.5 },
  Regular: { x: 1449.84, line: 1.6 },
  Black: { x: 2933.4, line: 3.1 },
};

/** The house along the middle of its line: corners clockwise from the lower left, each rounded by 2. */
const walls = [
    [3.5, 20],
    [3.5, 11.43],
    [12, 3.84],
    [20.5, 11.43],
    [20.5, 20],
  ],
  round = 2;
const door = { x: 12, y: 16, r: 2.3 };

const minus = (a, b) => [a[0] - b[0], a[1] - b[1]],
  plus = (a, b, f = 1) => [a[0] + b[0] * f, a[1] + b[1] * f];
const unit = (v) => {
  const l = Math.hypot(...v);
  return [v[0] / l, v[1] / l];
};

/** The walls `d` further out: for each corner where its rounding begins, the two handles and where it ends. */
function corners(d) {
  const n = walls.length,
    r = Math.max(round + d, 0.05);
  return walls.map((p, i) => {
    const a = unit(minus(p, walls[(i + n - 1) % n])),
      b = unit(minus(walls[(i + 1) % n], p)); // the ways in and out
    const turn = Math.acos(a[0] * b[0] + a[1] * b[1]),
      t = Math.tan(turn / 2);
    const tip = plus(plus(p, [a[1], -a[0]], d), a, d * t),
      reach = r * t,
      k = (4 / 3) * Math.tan(turn / 4) * r;
    return [plus(tip, a, -reach), plus(tip, a, k - reach), plus(tip, b, reach - k), plus(tip, b, reach)];
  });
}

const L = (...p) => p.map((q) => ['L', q]);
const C = (a, b, c) => [['C', a, b, c]];
/** An arch of radius r, up from the ground at `y`: from its left foot over the top to the right one. */
function arch(r, y) {
  const k = 0.5522847498 * r,
    { x, y: top } = door;
  return [
    ...L([x - r, y], [x - r, top]),
    ...C([x - r, top - k], [x - k, top - r], [x, top - r]),
    ...C([x + k, top - r], [x + r, top - k], [x + r, top]),
    ...L([x + r, y]),
  ];
}
/** The walls round from the lower left corner's end to its beginning. */
function around(d) {
  const c = corners(d);
  return [...L(c[0][3]), ...c.slice(1).flatMap((q) => [...L(q[0]), ...C(q[1], q[2], q[3])])];
}
const closing = (d) => {
  const c = corners(d)[0];
  return [...L(c[0]), ...C(c[1], c[2], c[3])];
};
/** The same way, the other way round (what it encloses is a hole). */
function back(path) {
  const ends = path.map((s) => s.at(-1)),
    way = [['L', ends.at(-1)]];
  for (let i = path.length - 1; i > 0; i--)
    way.push(path[i][0] === 'L' ? ['L', ends[i - 1]] : ['C', path[i][2], path[i][1], ends[i - 1]]);
  return way;
}

function house(line, filled) {
  const h = line / 2,
    ground = 20 - h;
  if (filled) return [[...around(h), ...back(arch(door.r, 20 + h)), ...closing(h)]];
  return [
    [...around(h), ...closing(h)],
    back([...around(-h), ...back(arch(door.r + h, ground)), ...closing(-h)]),
    back(arch(door.r - h, ground)),
  ];
}

function template(filled) {
  const line = (id, x1, x2, y1, y2) =>
    `<line id="${id}" x1="${x1}" x2="${x2}" y1="${y1}" y2="${y2}" style="fill:none;stroke:#27AAE1;stroke-width:0.5"/>`;
  const guides = [
    ['S', 0],
    ['M', 430],
    ['L', 860],
  ].flatMap(([s, down]) => [
    line(`Baseline-${s}`, 263, 3036, base + down, base + down),
    line(`Capline-${s}`, 263, 3036, cap + down, cap + down),
  ]);
  const shapes = Object.entries(weights).map(([name, w]) => {
    const at = ([x, y]) => `${(w.x + (x - 12) * scale).toFixed(3)} ${(middle + (y - 12) * scale).toFixed(3)}`;
    const half = (8.5 + w.line / 2) * scale + 9;
    guides.push(
      line(`left-margin-${name}-S`, w.x - half, w.x - half, 600.785, 720.121),
      line(`right-margin-${name}-S`, w.x + half, w.x + half, 600.785, 720.121),
    );
    const d = house(w.line, filled)
      .map((path) => path.map((s, i) => (i ? s[0] : 'M') + s.slice(1).map(at).join(' ')).join('') + 'Z')
      .join('');
    return `<g id="${name}-S"><path d="${d}"/></g>`;
  });
  return `<?xml version="1.0" encoding="UTF-8"?>
<svg version="1.1" xmlns="http://www.w3.org/2000/svg" width="3300" height="2200">
 <g id="Notes"><text id="template-version" x="3036" y="1933">Template v.3.0</text></g>
 <g id="Guides">
  ${guides.join('\n  ')}
 </g>
 <g id="Symbols">
  ${shapes.reverse().join('\n  ')}
 </g>
</svg>
`;
}

for (const [name, filled] of [
  ['santiago.house', false],
  ['santiago.house.fill', true],
]) {
  mkdirSync(`${out}${name}.symbolset`, { recursive: true });
  writeFileSync(`${out}${name}.symbolset/${name}.svg`, template(filled));
  writeFileSync(
    `${out}${name}.symbolset/Contents.json`,
    JSON.stringify(
      { info: { author: 'xcode', version: 1 }, symbols: [{ filename: `${name}.svg`, idiom: 'universal' }] },
      null,
      2,
    ) + '\n',
  );
}
