// Writes the web app's look into Design/: its CSS colours (Palette.swift, between the marks), its shadows and curves (WebLook.swift) and its
// icons (WebIcons.swift). The web is the only place where they are written by hand; run this after it changed there.
//   node ios/scripts/build-web-look.mjs            (--check: only say whether the files are up to date)
import { readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const root = new URL("../../", import.meta.url), design = new URL("ios/Santiago/Design/", root);
const read = (path) => readFileSync(new URL(path, root), "utf8").replace(/\r\n/g, "\n");
const html = read("index.html"), travel = read("travel.css"), tour = read("onboarding.css");
const camel = (name) => name.replace(/[^\p{L}\p{N}]+(\p{L}|\p{N})?/gu, (_, c) => (c || "").toUpperCase()).replace(/^\p{Lu}+/u, (c) => c.toLowerCase());
const fail = (text) => { throw new Error(text); };

// ---- The variables, as the cascade leaves them: index.html, then travel.css; a dark rule always wins at night ----

const sheets = [html.slice(html.indexOf("<style>"), html.lastIndexOf("</style>")), travel, tour].map((css) => css.replace(/\/\*[\s\S]*?\*\//g, "")
  .replace(/@(?:media|supports|keyframes)[^{]*\{(?:[^{}]*\{[^{}]*\})*[^{}]*\}/g, "")); // (what holds on every phone)
function variables(selector) {
  const found = {};
  for (const css of sheets) {
    for (const [, head, body] of css.matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
      if (head.trim() !== selector) continue;
      for (const [, name, value] of body.matchAll(/--([\w-]+):\s*([^;]+);?/g)) found[name] = value.trim();
    }
  }
  return Object.keys(found).length ? found : fail(`no variables in ${selector}`);
}
const dark = ':root[data-theme="dark"]';
const scopes = [[":root", dark], [".kj", `${dark} .kj`], [".set-page", `${dark} .set-page`], [".ob", `${dark} .ob`]].map((pair) => pair.map(variables));
const [rootDay, rootNight] = scopes[0];

/** A value with its var()s replaced, for the day or the night, inside one of the scopes. */
function resolve(value, [day, night], isNight) {
  const at = (name) => (isNight ? night[name] ?? rootNight[name] : undefined) ?? day[name] ?? rootDay[name] ?? fail(`--${name}?`);
  while (/var\(--/.test(value)) value = value.replace(/var\(--([\w-]+)(?:,[^()]*)?\)/g, (_, name) => at(name));
  return value;
}

/** [r, g, b, a], 0…255 and 0…1. */
function colour(text) {
  const mix = /^color-mix\(in srgb, (.+) (\d+)%, (.+)\)$/.exec(text);
  if (mix) { const a = colour(mix[1]), b = colour(mix[3]), f = mix[2] / 100; return a.map((v, i) => (i < 3 ? Math.round(v * f + b[i] * (1 - f)) : 1)); }
  const rgb = /^rgba?\(([^)]+)\)$/.exec(text);
  if (rgb) { const [r, g, b, a = 1] = rgb[1].split(",").map(Number); return [r, g, b, a]; }
  let hex = /^#([0-9a-f]+)$/i.exec(text)?.[1];
  if (!hex) return null;
  if (hex.length <= 4) hex = [...hex].map((c) => c + c).join("");
  const [r, g, b, a = 255] = hex.match(/../g).map((c) => parseInt(c, 16));
  return [r, g, b, Math.round((a / 255) * 1000) / 1000];
}
const hex = ([r, g, b]) => "0x" + [r, g, b].map((v) => v.toString(16).padStart(2, "0")).join("").toUpperCase();

// Increase Contrast, which the web does not have: quiet words as strong as the others, lines that can be seen. By day and at night.
const STRONG = {
  "bar-secondary": ["#3a3a3e", "#d8d8dc"], "ink-2": ["#2c313a", "#e2e5ea"], "ink-3": ["#3c434d", "#c9ced6"], hair: ["#767676", "#8e8e8e"], line: ["#767676", "#8e8e8e"],
  "accent-ink": ["#22334f", "#c6d4f0"], alert: ["#7d2549", "#f3b9ce"], warn: ["#7a2f13", "#ffb08c"], handle: ["#5f6672", "#a3a9b4"],
};
// (:root has a --card and a --glass of its own; its --card is used nowhere. The tour says the settings' colours again)
const SKIP = new Set(["card@0", "sp-bg@3", "sp-card@3", "sp-fill@3", "sp-off@3"]);

const colours = [], curves = [], shadows = [];
scopes.forEach((scope, i) => {
  for (const name of Object.keys(scope[0])) {
    if (SKIP.has(`${name}@${i}`)) continue;
    const [day, night] = [false, true].map((isNight) => resolve((isNight && scope[1][name]) || scope[0][name], scope, isNight));
    const id = camel(name);
    if (/^cubic-bezier/.test(day)) curves.push([id, day]);
    else if (/cubic-bezier/.test(day)) curves.push([id, /cubic-bezier\([^)]*\)/.exec(day)[0], /([\d.]+)s/.exec(day)[1]]);
    else if (/shadow/.test(name)) shadows.push([id, day, night]);
    else {
      const [a, b] = [colour(day), colour(night)];
      if (!a || !b) continue; // (a length)
      const opacity = a[3] < 1 || b[3] < 1 ? `, opacity: (${a[3]}, ${b[3]})` : "";
      const same = STRONG[name] ?? STRONG[/^var\(--([\w-]+)\)$/.exec(scope[0][name])?.[1]];
      const strong = same ? `, strong: (${same.map((c) => hex(colour(c))).join(", ")})` : "";
      colours.push(`    static let ${id} = Color(light: ${hex(a)}, dark: ${hex(b)}${opacity}${strong})`);
    }
  }
});

const layers = (text) => text.split(/,(?![^(]*\))/).map((layer) => {
  const parts = layer.trim().match(/rgba?\([^)]*\)|\S+/g), tint = colour(parts.find((p) => /^(#|rgb)/.test(p)));
  const [x, y, blur, spread = 0] = parts.filter((p) => !/^(#|rgb)/.test(p)).map(parseFloat);
  return `.init(x: ${x}, y: ${y}, blur: ${blur}, spread: ${spread}, color: ${hex(tint)}, opacity: ${tint[3]})`;
}).join(", ");

// ---- The icons ----

/** The object or the text a constant of a TypeScript file is set to. `known`: what its value uses. */
function constant(file, name, known = {}) {
  const text = read(file), start = text.search(new RegExp(`const ${name}\\b`));
  if (start < 0) fail(`${name} in ${file}?`);
  let i = text.slice(start).search(/ = /) + start + 3, depth = 0, quote = "";
  const from = i;
  for (; i < text.length; i++) {
    const c = text[i];
    if (quote) { if (c === quote) quote = ""; continue; }
    if (c === "'" || c === "`" || c === '"') quote = c;
    else if ("([{".includes(c)) depth++;
    else if (")]}".includes(c)) depth--;
    else if (!depth && (c === ";" || (c === "," && depth === 0))) break;
  }
  return new Function(...Object.keys(known), `return (${text.slice(from, i)});`)(...Object.values(known));
}
const PIN_SVG = constant("src/app/search.ts", "PIN_SVG"), ic = (c, svg, fg) => ({ color: `var(--${c})`, fg, svg }), path = (d) => `<path d="${d}"/>`;
const paths = (all) => Object.fromEntries(Object.entries(all).map(([k, d]) => [k, path(d)]));
const addons = Object.fromEntries([...read("src/extensions/runtime.ts").matchAll(/ext\('([\w-]+)'[\s\S]*?\{ path: '([^']+)', color: '([^']+)'(?:, ink: '([^']+)')? \}/g)]
  .map(([, id, d, color, fg]) => [id, { svg: path(d), color, fg }]));
const events = Object.fromEntries([...read("src/extensions/events/index.ts").matchAll(/^ {2}\['(\w+)', '(#\w+)', '[^']+', '([^']+)'(?:, '(#\w+)')?\]/gm)].map(([, id, color, d, fg]) => [id, { svg: path(d), color, fg }]));
const element = (id) => new RegExp(`id="${id}"[\\s\\S]*?<svg[\\s\\S]*?</svg>`).exec(html)?.[0].replace(/^[\s\S]*<svg/, "<svg") ?? fail(`#${id}?`);
const ofClass = (name) => new RegExp(`<svg class="${name}"[\\s\\S]*?</svg>`).exec(html)?.[0] ?? fail(`svg.${name}?`);
/** The rows of the settings, each by its title. */
const settings = Object.fromEntries([...html.matchAll(/<span class="set-ic" style="--c:([^;"]+)(?:;--f:(#\w+))?"[^>]*>(<svg(?:(?!<\/svg>)[\s\S])*<\/svg>)<\/span>\s*<(?:span|div) class="set-text"[^>]*>\s*<b[^>]*>([^<]+)</g)]
  .map(([, color, fg, svg, title]) => [title.replace(/&\w+;/g, " "), { svg, color, fg }]));

/** The icons of the add-ons' own settings, each by a word that stands before it in its file. */
const preference = (file, word) => {
  const text = read(`src/extensions/${file}`), [, d, color, fg] = /icon: \{ path: '([^']+)', color: '([^']+)'(?:, ink: '([^']+)')? \}/.exec(text.slice(text.indexOf(word))) ?? fail(`${word}?`);
  return { svg: path(d), color, fg };
};

/** The shapes of the tour's drawing, those of one class together. */
function tourArt() {
  const art = constant("src/onboarding.ts", "ART"), head = /<svg[^>]*>/.exec(art)[0], found = {};
  for (const [shape, name] of art.matchAll(/<(?:path|rect|circle) class="a-(\w+)"[^>]*>/g)) found[name] = (found[name] ?? "") + shape;
  return Object.fromEntries(Object.entries(found).map(([name, shapes]) => [name, `${head}${shapes}</svg>`]));
}

/** Group in WebIcon, where it is from, the width of its lines where the web shows it, the icons. */
const GROUPS = [
  ["K", "src/app/sheet.ts KICON: journeys, places, everything in a sheet", 2, constant("src/app/sheet.ts", "KICON")],
  ["Kind", "src/app/search.ts KIND: what a result is, with the colour of its disc", 2.2, constant("src/app/search.ts", "KIND", { ic, PIN_SVG })],
  ["Saved", "src/app/saved-places-ui.ts: home, work, a star, a journey", 2.2, { ...constant("src/app/saved-places-ui.ts", "ICON"), journey: constant("src/app/saved-places-ui.ts", "JOURNEY_ICON") }],
  ["Search", "The other signs in the results and the categories", 2.2, {
    route: constant("src/app/search-history-ui.ts", "TRIP_ICON"), clock: constant("src/app/search-history-ui.ts", "CLOCK_ICON"), remove: constant("src/app/search-history-ui.ts", "X_SVG"),
    fill: constant("src/app/search-pins.ts", "FILL_SVG"), onMap: constant("src/app/search-pins.ts", "MAP_SVG"), board: constant("src/app/categories.ts", "BOARD_ICON"),
  }],
  ["Bar", "index.html: over the map (the search bar, the menu, the round buttons, the credit)", 2.4, {
    pin: ofClass("pin-art to"), clear: '<svg viewBox="0 0 10 10" stroke-width="2"><path d="M1.5 1.5l7 7M8.5 1.5l-7 7"/></svg>', plan: ofClass("ic-plan"), swap: ofClass("ic-swap"),
    chevron: '<svg viewBox="0 0 12 12"><path d="M2.5 4.5L6 8l3.5-3.5"/></svg>', plus: path("M12 5v14M5 12h14"), options: element("journeyPrefs"), back: element("jEdit"),
    dots: ofClass("ic-dots"), close: ofClass("ic-close"), maps: ofClass("ic-map"), satellite: element("barSatellite"), events: element("eventsBtn"), addons: element("addonsBtn"),
    settings: element("settingsBtn"), views: element("viewsBtn"), north: element("northBtn"), locate: element("locateBtn"), closePage: element("settingsClose"),
    find: /<label class="lang-find">\s*(<svg[\s\S]*?<\/svg>)/.exec(html)[1],
  }],
  ["Settings", "index.html: the rows of the settings by their titles, with the colour of their tiles", 2.1, {
    ...settings, chevron: ofClass("set-chev"), minus: '<svg viewBox="0 0 16 16"><path d="M3 8h10"/></svg>', plus: '<svg viewBox="0 0 16 16"><path d="M3 8h10M8 3v10"/></svg>',
    lock: /class="set-foot set-private"[^>]*>(<svg[\s\S]*?<\/svg>)/.exec(html)[1],
  }],
  ["Addon", "src/extensions/runtime.ts: the add-ons by their ids", 2.1, addons],
  ["Preference", "src/extensions: the add-ons' own settings, with the colour of their tiles", 2.1, {
    firstPerson: preference("station-3d/index.ts", "'firstPerson'"), lowVision: preference("events/index.ts", "'lowVision'"), women: preference("events/index.ts", "'women'"),
    tripHistory: preference("fares/index.ts", "'Trip history'"), lifts: preference("ski/index.ts", "'Lift busyness'"), speed: preference("sport-area.ts", "title: tr.title"),
  }],
  ["Event", "src/extensions/events: the kinds of events", 2, events],
  ["EventPage", "src/extensions/events: the rows of an event's page", 2.4, Object.fromEntries([...read("src/extensions/events/index.ts").matchAll(/evRow\('([^']+)'/g)]
    .map(([, svg], i) => [["time", "place", "cost"][i], `<svg viewBox="0 0 24 24">${svg}</svg>`]))],
  ["Hike", "src/extensions/hiking: a hike's card, beside those of a place's", 2.2, (({ file, swap, trash }) => ({ file, swap, trash }))(constant("src/extensions/hiking/index.ts", "ICON", { svg: path, GLYPH: "" }))],
  ["Sport", "src/extensions/ski and mtb: on the slopes and the trails", 2, {
    ski: constant("src/extensions/ski/index.ts", "SKIER"), bike: constant("src/extensions/mtb/index.ts", "BIKE"), map: constant("src/extensions/ski/index.ts", "MAP_ICON"),
    close: constant("src/extensions/sport-area.ts", "CLOSE_ICON"),
  }],
  ["Card", "src/app/place-sheet.ts: a place's sheet", 2.2, constant("src/app/place-sheet.ts", "ICON", { svg: (inner) => inner })],
  ["Glyph", "src/map-layers.ts and src/app/search-places.ts: places on the map", 2, paths({ ...constant("src/map-layers.ts", "GLYPHS"), ...constant("src/app/search-places.ts", "ICON_PATH") })],
  ["Step", "src/app/journey-steps.ts: what comes, on a stop's board", 2, (({ train, tram, bus, boat, cable }) => ({ train, tram, bus, boat, cable }))(constant("src/app/journey-steps.ts", "MODE_ICON"))],
  ["Station", "src/station-view.ts: the station in 3D", 2, (({ up, down }) => ({ up, down }))(constant("src/station-view.ts", "ICON"))],
  ["Tour", "src/onboarding.ts, onboarding.css: the demo's signs, its button to go faster, the tick of a choice", 2, {
    ...constant("src/onboarding.ts", "ICONS", { svg: (inner) => inner }),
    fast: `<svg viewBox="0 0 24 24" fill="currentColor">${path(/svg\('<path d="([^"]+)" \/>'\)\}<span><b>Hold/.exec(read("src/onboarding.ts"))[1])}</svg>`,
    tick: `<svg viewBox="0 0 14 14" stroke-width="2.4">${path(/viewBox='0 0 14 14'[^"]*?%3Cpath d='([^']+)'/.exec(tour)[1])}</svg>`,
  }],
  ["TourArt", "src/onboarding.ts ART: the drawing of the first page, by its classes", 1, tourArt()],
  ["Need", "src/onboarding.ts: what makes a way hard, with the colour of its tile", 2.1,
    Object.fromEntries(constant("src/onboarding.ts", "NEEDS").map(([id, color, , , svg]) => [id, ic(color, svg, color === "sun" ? "#344D77" : "")]))],
];

const attributes = (tag) => Object.fromEntries([...tag.matchAll(/([\w-]+)="([^"]*)"/g)].map(([, k, v]) => [k, v]));
/** A shape as a path. */
function outline(tag, a) {
  const n = (k) => Number(a[k] ?? 0);
  if (tag === "path") return a.d;
  if (tag === "circle") return `M${n("cx") - n("r")} ${n("cy")}a${n("r")} ${n("r")} 0 1 0 ${2 * n("r")} 0a${n("r")} ${n("r")} 0 1 0 ${-2 * n("r")} 0z`;
  const [x, y, w, h, r] = [n("x"), n("y"), n("width"), n("height"), n("rx")];
  return `M${x + r} ${y}h${w - 2 * r}a${r} ${r} 0 0 1 ${r} ${r}v${h - 2 * r}a${r} ${r} 0 0 1 ${-r} ${r}h${2 * r - w}a${r} ${r} 0 0 1 ${-r} ${-r}v${2 * r - h}a${r} ${r} 0 0 1 ${r} ${-r}z`;
}
const ARGUMENTS = { M: 2, L: 2, H: 1, V: 1, C: 6, S: 4, Q: 4, A: 7, Z: 0 };
/** SVG's path in the four commands the app reads: M, L, C with absolute points, and Z. */
function absolute(d) {
  const out = [], number = (v) => String(Math.round(v * 1000) / 1000);
  let [x, y, sx, sy] = [0, 0, 0, 0], handle = null;
  const put = (command, ...p) => out.push(command + p.map(number).join(" "));
  const curve = (a, b, c, e, f, g) => { put("C", a, b, c, e, f, g); handle = [c, e]; [x, y] = [f, g]; };
  for (const [, letter, rest] of d.matchAll(/([a-zA-Z])([^a-zA-Z]*)/g)) {
    let command = letter.toUpperCase();
    const isRelative = letter !== command, count = ARGUMENTS[command] ?? fail(`${letter} in ${d}`);
    const numbers = [];
    // (an arc's two flags may stand together with what follows them: "a4 4 0 012 3")
    for (let text = rest; (text = text.replace(/^[\s,]+/, ""));) {
      const isFlag = command === "A" && [3, 4].includes(numbers.length % 7);
      const m = isFlag ? /^[01]/.exec(text) : /^-?(?:\d+\.?\d*|\.\d+)(?:e-?\d+)?/.exec(text);
      if (!m) fail(`${text} in ${d}`);
      numbers.push(+m[0]);
      text = text.slice(m[0].length);
    }
    if (!count) { out.push("Z"); [x, y] = [sx, sy]; handle = null; continue; }
    for (let i = 0; i < numbers.length; i += count) {
      const a = numbers.slice(i, i + count), at = (k, axis) => a[k] + (isRelative ? (axis ? y : x) : 0);
      if (command === "M") { [x, y] = [at(0, 0), at(1, 1)]; [sx, sy] = [x, y]; put("M", x, y); handle = null; command = "L"; continue; }
      if (command === "L") { [x, y] = [at(0, 0), at(1, 1)]; put("L", x, y); handle = null; }
      if (command === "H") { x = at(0, 0); put("L", x, y); handle = null; }
      if (command === "V") { y = at(0, 1); put("L", x, y); handle = null; }
      if (command === "C") curve(at(0, 0), at(1, 1), at(2, 0), at(3, 1), at(4, 0), at(5, 1));
      if (command === "S") { const h = handle ? [2 * x - handle[0], 2 * y - handle[1]] : [x, y]; curve(...h, at(0, 0), at(1, 1), at(2, 0), at(3, 1)); }
      if (command === "Q") { const q = [at(0, 0), at(1, 1)], e = [at(2, 0), at(3, 1)], t = (p, o) => o + (2 / 3) * (p - o); curve(t(q[0], x), t(q[1], y), t(q[0], e[0]), t(q[1], e[1]), ...e); handle = null; }
      if (command === "A") { arc(x, y, a[0], a[1], a[2], a[3], a[4], at(5, 0), at(6, 1), curve); handle = null; }
    }
  }
  return out.join("");
}
/** An arc as curves of a quarter turn at most (SVG 1.1, F.6). */
function arc(x1, y1, rx, ry, turn, isLarge, isSweep, x2, y2, curve) {
  if (!rx || !ry || (x1 === x2 && y1 === y2)) return;
  const f = (turn * Math.PI) / 180, cos = Math.cos(f), sin = Math.sin(f);
  const px = (cos * (x1 - x2) + sin * (y1 - y2)) / 2, py = (-sin * (x1 - x2) + cos * (y1 - y2)) / 2;
  const grow = Math.sqrt(Math.max(1, (px / rx) ** 2 + (py / ry) ** 2)), [a, b] = [rx * grow, ry * grow];
  const k = (isLarge === isSweep ? -1 : 1) * Math.sqrt(Math.max(0, (a * a * b * b - a * a * py * py - b * b * px * px) / (a * a * py * py + b * b * px * px)));
  const qx = (k * a * py) / b, qy = (-k * b * px) / a, cx = cos * qx - sin * qy + (x1 + x2) / 2, cy = sin * qx + cos * qy + (y1 + y2) / 2;
  const from = Math.atan2((py - qy) / b, (px - qx) / a);
  let by = Math.atan2((-py - qy) / b, (-px - qx) / a) - from;
  if (isSweep && by < 0) by += 2 * Math.PI;
  if (!isSweep && by > 0) by -= 2 * Math.PI;
  const steps = Math.max(1, Math.ceil(Math.abs(by) / (Math.PI / 2) - 1e-6)), step = by / steps, t = (4 / 3) * Math.tan(step / 4);
  const at = (u, v) => [cx + a * cos * u - b * sin * v, cy + a * sin * u + b * cos * v];
  for (let i = 0; i < steps; i++) {
    const p = from + i * step, q = p + step;
    curve(...at(Math.cos(p) - t * Math.sin(p), Math.sin(p) + t * Math.cos(p)), ...at(Math.cos(q) + t * Math.sin(q), Math.sin(q) - t * Math.cos(q)),
      ...(i === steps - 1 ? [x2, y2] : at(Math.cos(q), Math.sin(q))));
  }
}
const swiftColour = (text) => { const name = /^var\(--([\w-]+)\)$/.exec(text)?.[1]; return name ? `Palette.${camel(name)}` : `Color(hex: ${hex(colour(text))})`; };

function drawn(icon, width, isAlong) {
  const { svg, color, fg } = typeof icon === "string" ? { svg: icon } : icon;
  const head = attributes(/<svg[^>]*>/.exec(svg)?.[0] ?? ""), box = (head.viewBox ?? "0 0 24 24").split(" ").map(Number);
  const parts = [...svg.matchAll(/<(path|circle|rect)\b([^>]*)>/g)].map(([, tag, rest]) => {
    const a = attributes(rest), fill = a.fill ?? head.fill ?? "none", d = `"${absolute(outline(tag, a))}"`;
    const more = [];
    if (a["stroke-width"]) more.push(`width: ${a["stroke-width"]}`);
    // (a shape filled in the web's CSS has a line round it too, unless the icon as a whole is a filled one)
    const isOnlyFilled = a.stroke === "none" || fill.startsWith("#") || head.fill === "currentColor" || a.opacity;
    if (fill.startsWith("#")) more.push(`color: Color(hex: ${hex(colour(fill))})`);
    if (a.opacity) more.push(`opacity: ${Number(a.opacity)}`);
    return `${fill === "none" ? ".line" : isOnlyFilled ? ".fill" : ".both"}(${[d, ...more].join(", ")})`;
  });
  const own = head["stroke-width"] ?? width, cap = head.fill === "none" && !head["stroke-linecap"] ? ", cap: .butt" : "";
  const size = box.join() === "0,0,24,24" ? "" : `box: CGRect(x: ${box[0]}, y: ${box[1]}, width: ${box[2]}, height: ${box[3]}), `;
  const tile = color ? `, tile: ${swiftColour(color)}${fg ? `, ink: ${swiftColour(fg)}` : ""}` : "";
  return `WebIcon(${size}width: ${own}, [${parts.join(", ")}]${cap}${tile}${isAlong ? ", isAlong: true" : ""})`;
}
// Those that point on or back along the words: the other way where one reads from the right. All others stay as they are drawn (a turn left is one everywhere).
const ALONG = new Set(["K.back", "K.right", "K.go", "Bar.back", "Bar.plan", "Settings.chevron", "Card.back", "Card.go"]);
for (const at of ALONG) { const [g, id] = at.split("."); if (!GROUPS.some(([name, , , icons]) => name === g && Object.keys(icons).some((k) => camel(k) === id))) fail(`no icon ${at}`); }
const NAMED = new Set(["Glyph"]);
const RESERVED = new Set(["return", "case", "switch", "in", "is", "as", "default"]);
const groups = GROUPS.map(([name, from, width, icons]) => `    /// ${from}\n    enum ${name} {\n${Object.entries(icons)
  .map(([id, icon]) => { const n = camel(id); return `        static let ${RESERVED.has(n) ? `\`${n}\`` : n} = ${drawn(icon, width, ALONG.has(`${name}.${n}`))}`; }).join("\n")}${NAMED.has(name)
  ? `\n        /// By the names the web's data has for them.\n        static let named: [String: WebIcon] = [${Object.keys(icons).map((id) => `"${id}": ${camel(id)}`).join(", ")}]` : ""}\n    }`);

// ---- The files ----

const note = "// Written by scripts/build-web-look.mjs from the web app: change it there and run the script.";
const paletteFile = new URL("Palette.swift", design), palette = readFileSync(paletteFile, "utf8").replace(/\r\n/g, "\n");
const [begin, end] = ["    // web:begin", "    // web:end"];
if (!palette.includes(begin)) fail("Palette.swift has lost its marks");
const points = (c) => /\(([^)]*)\)/.exec(c)[1].split(",").map(Number).join(", ");
const files = [
  [paletteFile, `${palette.slice(0, palette.indexOf(begin))}${begin} (scripts/build-web-look.mjs writes this part)\n${colours.join("\n")}\n${palette.slice(palette.indexOf(end))}`],
  [new URL("WebLook.swift", design), `${note}\nimport SwiftUI

extension WebShadow {
${shadows.map(([id, day, night]) => `    /// ${day}\n    static let ${id} = WebShadow(light: [${layers(day)}],\n${" ".repeat(24 + id.length + 6)}dark: [${layers(night)}])`).join("\n")}
}

extension WebCurve {
${curves.map(([id, c, s]) => `    static let ${id} = WebCurve(${points(c)}${s ? `, duration: ${Number(s)}` : ""})`).join("\n")}
}
`],
  [new URL("WebIcons.swift", design), `${note}\nimport SwiftUI\n\nextension WebIcon {\n${groups.join("\n\n")}\n}\n`],
];
let stale = 0;
for (const [url, text] of files) {
  let old = "";
  try { old = readFileSync(url, "utf8").replace(/\r\n/g, "\n"); } catch { /* new */ }
  if (old === text) continue;
  stale++;
  if (process.argv.includes("--check")) console.error(`${fileURLToPath(url)} is not what the web has: run node ios/scripts/build-web-look.mjs`);
  else writeFileSync(url, text);
}
console.log(`${colours.length} colours, ${shadows.length} shadows, ${curves.length} curves, ${GROUPS.reduce((n, g) => n + Object.keys(g[3]).length, 0)} icons; ${stale} of ${files.length} files ${process.argv.includes("--check") ? "out of date" : "written"}`);
if (stale && process.argv.includes("--check")) process.exit(1);
