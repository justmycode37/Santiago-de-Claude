// The map's ground: the web app's own style, made by the web app's own code.
//
//   node ios/scripts/build-map-style.mjs     (after `npm ci`)
//       fetches swisstopo's two styles and writes Santiago/Resources/Data/Map/ground-light.json, ground-dark.json and
//       ground-satellite.json
//
// The dark colours are src/map-style.ts (makeDarkStyle), the order of the layers and what is left out src/app/terrain.ts (terrainStyle, of a map
// that lies flat): both run here as they are, so there is nothing to keep the same by hand. Of our own is only where the app puts its things:
// under "slot-shapes", below the first name, the lines and areas of its layers, and on top "name-room" (Map/NameRoom.swift).
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "../.."), out = join(root, "ios/Santiago/Resources/Data/Map");

/** The web's code, with a map that lies flat in place of the one on a page. */
async function web() {
  const code = await build({
    stdin: { contents: `export { STYLE_URL, SATELLITE_STYLE_URL, makeDarkStyle } from "./src/map-style.ts"; export { terrainStyle } from "./src/app/terrain.ts"; export { fetchStyleWithTiles } from "./src/tilejson.ts";`, resolveDir: root },
    bundle: true, write: false, format: "esm", platform: "neutral", logLevel: "error",
    banner: { js: "globalThis.addEventListener ??= () => {};" },
    plugins: [{ name: "flat", setup(b) {
      b.onResolve({ filter: /\/(map|lazy)\.ts$/ }, (a) => (a.importer.endsWith("terrain.ts") ? { path: a.path, namespace: "flat" } : null));
      b.onLoad({ filter: /.*/, namespace: "flat" }, () => ({ contents: "export const map = { getPitch: () => 0 }, load = () => {};" }));
    } }],
  });
  return import("data:text/javascript;base64," + Buffer.from(code.outputFiles[0].contents).toString("base64"));
}
const { STYLE_URL, SATELLITE_STYLE_URL, makeDarkStyle, terrainStyle, fetchStyleWithTiles } = await web();

// Under a journey the web takes these away, and all names (src/app/overlays.ts): the app does so too, by this name in the layer.
const hides = readFileSync(join(root, "src/app/overlays.ts"), "utf8").match(/TRANSIT_HIDE = \/(.+)\/;/)?.[1];
if (!hides) throw new Error("src/app/overlays.ts has no TRANSIT_HIDE any more");
const TRANSIT_HIDE = new RegExp(hides);

const ROOM = { id: "name-room", type: "symbol", source: "name-room", layout: { "icon-image": ["get", "picture"], "icon-offset": ["array", "number", 2, ["get", "offset"]],
  "icon-allow-overlap": true, "icon-ignore-placement": false, "icon-padding": 0 } };
const SLOT = { id: "slot-shapes", type: "background", layout: { visibility: "none" } };

function write(name, base) {
  const style = structuredClone(base);
  terrainStyle(style, name === "dark", name === "satellite");
  // (the flat map has no relief: the world draws its own)
  const layers = style.layers.filter((l) => l.source !== "terrain-dem" && l.layout?.visibility !== "none").map(({ metadata, ...l }) => l);
  const used = new Set(layers.map((l) => l.source)), sources = Object.fromEntries(Object.entries(style.sources).filter(([id]) => used.has(id)));
  const names = layers.findIndex((l) => l.type === "symbol");
  layers.splice(names, 0, SLOT);
  const text = JSON.stringify({ version: 8, name: `Santiago ${name}`, metadata: { "journey-hides": layers.filter((l) => l !== SLOT && (l.type === "symbol" || TRANSIT_HIDE.test(l.id))).map((l) => l.id) },
    // (fadeDuration of src/app/map.ts)
    transition: { duration: 120, delay: 0 }, sources: { ...sources, "name-room": { type: "geojson", data: { type: "FeatureCollection", features: [] } } },
    sprite: style.sprite, glyphs: style.glyphs, layers: [...layers, ROOM] });
  writeFileSync(join(out, `ground-${name}.json`), text.replace(/hsl\((\d+), ?(\d+)%, ?(\d+)%\)/g, hex) + "\n");
  console.log(`ground-${name}.json: ${layers.length} layers, ${Object.keys(sources).join(", ")}, ${Math.round(text.length / 1024)} KB`);
}

/** The world in 3D reads the colours itself, and knows #rrggbb and rgb(). */
const hex = (_, h, s, l) => "#" + [0, 8, 4].map((n) => { const k = (n + h / 30) % 12, a = s / 100 * Math.min(l / 100, 1 - l / 100);
  return Math.round(255 * (l / 100 - a * Math.max(-1, Math.min(k - 3, 9 - k, 1)))).toString(16).padStart(2, "0"); }).join("");

const [light, photos] = await Promise.all([fetchStyleWithTiles(STYLE_URL), fetchStyleWithTiles(SATELLITE_STYLE_URL)]);
write("light", light);
write("dark", makeDarkStyle(light));
write("satellite", photos);

// What MapKeep fetches ahead: the tiles alone.
const [kept, tiles] = Object.entries(light.sources).find(([id]) => /^base/.test(id));
writeFileSync(join(out, "ground-kept.json"), JSON.stringify({ version: 8, name: "Santiago kept", sources: { [kept]: tiles },
  layers: [{ id: "water", type: "fill", source: kept, "source-layer": "water" }] }) + "\n");
