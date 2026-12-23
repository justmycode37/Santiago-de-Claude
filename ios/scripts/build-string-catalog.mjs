// The app's texts: from the code into the string catalog, with the web app's translations where they have the same text.
//
//   scripts/dev.sh build && node scripts/build-string-catalog.mjs
//       every text of the last build goes into Localizable.xcstrings (German, French and Italian filled from
//       src/i18n/*.json), what the code no longer has goes out, and app-strings.json (what the other languages are
//       translated from, Settings/Language/) is written. Says how many are still untranslated.
//   node scripts/build-string-catalog.mjs --missing [de]
//       the untranslated ones as JSON, to fill in
//   node scripts/build-string-catalog.mjs --add file.json
//       takes them back: { "Leave now": { "de": "…", "fr": "…", "it": "…" },
//       "%lld stops": { "de": { "one": "%lld Halt", "other": "%lld Halte" } } }
//
// A text with a count ("%lld stops") gets its form for one from SINGULAR below. A text the code only knows at run time (a
// kind of place from a table) stays in the catalog as long as the code has the words somewhere.
import { createHash } from "node:crypto";
import { existsSync, readFileSync, readdirSync, realpathSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const ios = join(dirname(fileURLToPath(import.meta.url)), ".."), app = join(ios, "Santiago");
// (what stands outside the app: its texts are translated here too, and each extension gets a small catalog of its own)
const SHARED = join(ios, "SantiagoShared"), EXTENSIONS = ["SantiagoWidgets", "SantiagoShare"];
const CATALOG = join(app, "Resources/Localizable.xcstrings"), LIST = join(app, "Resources/Data/Strings/app-strings.json");
const LANGS = ["de", "fr", "it"];
const SINGULAR = {
  stops: "stop", trips: "trip", events: "event", months: "month", days: "day", hours: "hour", minutes: "minute", changes: "change",
  coaches: "coach", places: "place", results: "result", stations: "station", vehicles: "vehicle", floors: "floor", steps: "step",
  metres: "metre", people: "person", journeys: "journey", stretches: "stretch", departures: "departure", rides: "ride", tickets: "ticket",
  walks: "walk", lifts: "lift", runs: "run", photos: "photo", reminders: "reminder", years: "year", dates: "date", seconds: "second", trains: "train",
  platforms: "platform", options: "option", seats: "seat", others: "other", levels: "level", routes: "route", tours: "tour", trails: "trail",
};
const args = process.argv.slice(2), read = (p) => JSON.parse(readFileSync(p, "utf8"));
const filesIn = (dir, ending) => readdirSync(dir, { recursive: true, encoding: "utf8" }).filter((f) => f.endsWith(ending)).map((f) => join(dir, f));
const catalog = read(CATALOG);

// ---- a text as the web app's files have it: what is filled in and the numbers as {1}, {2} …
const FORMAT = /%%|%(\d+\$)?(@|[-+0 #]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?[diouxXeEfgGaAcs])|(?<![\p{L}\d{])\d+(?:[.,:'’]\d+)*(?![\p{L}\d])/gu;
function mask(s) {
  const held = [];
  let n = 0;
  const text = s.replace(FORMAT, (m, at, kind) => (m === "%%" ? "%" : `{${held.push(kind ? `%${at ? parseInt(at) : ++n}$${kind}` : m)}}`));
  return { text, held, format: held.some((h) => h.startsWith("%")) };
}
function unmask(t, { held, format }) {
  for (let i = 1; i <= held.length; i++) if (t.split(`{${i}}`).length !== 2) return null;
  return (format ? t.replaceAll("%", "%%") : t).replace(/\{(\d+)\}/g, (m, i) => held[i - 1] ?? m);
}
const web = Object.fromEntries(LANGS.map((l) => [l, read(join(ios, `../src/i18n/${l}.json`))]));
const fromWeb = (l, s) => {
  // (the same words whether the apostrophe is straight or curly)
  const m = mask(s), t = web[l][m.text] ?? web[l][m.text.replaceAll("'", "’")] ?? web[l][m.text.replaceAll("’", "'")];
  return typeof t === "string" ? unmask(t, m) : null;
};
/** Nothing in it to translate: a number with its unit, a sign, a code. */
function same(s) {
  const t = mask(s).text;
  const words = t.replace(/\{\d+\}/g, "").replace(/\b(?:km\/h|km|kg|kWh|min|CHF|m|h|s)\b/g, "");
  return !/\p{L}/u.test(words) || /^[\p{Lu}\d{}\s·/-]{1,8}$/u.test(t);
}

const COUNTED = new RegExp(`%(?:\\d+\\$)?(?:lld|ld|d) (?:[a-z]+ ){0,2}?(${Object.keys(SINGULAR).join("|")})\\b`);
/** The English forms of a text that counts; null for the others. */
function forms(key) {
  // (with two numbers the catalog cannot tell which one counts)
  const m = (key.match(/%(?:\d+\$)?(?:lld|ld|d)/g) ?? []).length === 1 ? COUNTED.exec(key) : null, one = m && SINGULAR[m[1]];
  return one ? { one: key.slice(0, m.index) + m[0].slice(0, -m[1].length) + one + key.slice(m.index + m[0].length), other: key } : null;
}
const unit = (value) => ({ stringUnit: { state: "translated", value } });
const plural = (f) => ({ variations: { plural: { one: unit(f.one), other: unit(f.other) } } });
function save() {
  const strings = Object.fromEntries(Object.entries(catalog.strings).sort(([a], [b]) => (a < b ? -1 : 1)));
  writeFileSync(CATALOG, JSON.stringify({ sourceLanguage: "en", strings, version: "1.0" }, null, 2) + "\n");
  const list = Object.keys(strings).filter((k) => !same(k)).map((k) => JSON.stringify({ key: k, ...forms(k) }));
  writeFileSync(LIST, "[\n" + list.join(",\n") + "\n]\n");
}
const catalogOf = (x) => join(ios, x, "Localizable.xcstrings");
/** An extension's catalog: its texts as the app's has them. */
function writeExtension(x, keys) {
  const strings = Object.fromEntries([...keys].sort().map((k) => [k, catalog.strings[k] ?? {}]));
  writeFileSync(catalogOf(x), JSON.stringify({ sourceLanguage: "en", strings, version: "1.0" }, null, 2) + "\n");
}
const missing = (l) => Object.keys(catalog.strings).filter((k) => !same(k) && !catalog.strings[k].localizations?.[l]);

function showMissing(only) {
  const out = {};
  for (const l of only ? [only] : LANGS) for (const k of missing(l)) (out[k] ??= {})[l] = forms(k) ? { one: "", other: "" } : "";
  console.log(JSON.stringify(out, null, 1));
}

function add(file) {
  const kinds = (s) => (s.match(/%(?:\d+\$)?(@|(?:\.\d+)?[a-z]+)/g) ?? []).map((x) => x.replace(/^%\d+\$/, "%")).sort().join();
  let n = 0;
  for (const [key, tr] of Object.entries(read(file))) {
    if (!catalog.strings[key]) {
      console.error("not a text of the app: " + key);
      continue;
    }
    for (const [l, t] of Object.entries(tr)) {
      const parts = typeof t === "string" ? [t] : [t.one, t.other];
      if (parts.some((p) => !p)) continue;
      if (kinds(parts.at(-1)) !== kinds(key)) {
        console.error(`${l}: other places than the English: ${key} → ${parts.at(-1)}`);
        continue;
      }
      (catalog.strings[key].localizations ??= {})[l] = typeof t === "string" ? unit(t) : plural(t);
      n++;
    }
  }
  save();
  for (const x of EXTENSIONS) if (existsSync(catalogOf(x))) writeExtension(x, Object.keys(read(catalogOf(x)).strings));
  console.log(`${n} added`);
}

function sync() {
  // (the folder scripts/dev.sh builds into)
  const key = createHash("sha1").update(ios.replace(/\/$/, "") + "\n").digest("hex").slice(0, 8);
  const built = process.env.SANTIAGO_DERIVED ?? join(homedir(), `Library/Developer/Xcode/DerivedData/Santiago-${key}`);
  const files = filesIn(join(built, "Build/Intermediates.noindex/Santiago.build"), ".stringsdata");
  if (!files.length) throw new Error("no build yet: scripts/dev.sh build");
  const sources = [app, SHARED, ...EXTENSIONS.map((x) => join(ios, x))].flatMap((d) => filesIn(d, ".swift")).map((f) => realpathSync(f)), there = new Set(sources), inCode = new Set();
  const own = Object.fromEntries(EXTENSIONS.map((x) => [x, new Set()]));
  for (const f of files) {
    const d = read(f), extension = EXTENSIONS.find((x) => f.includes(`/${x}.build/`));
    // (the compiler may have come by another way to the same file: /tmp is /private/tmp)
    if (!existsSync(d.source) || !there.has(realpathSync(d.source))) continue;
    for (const s of d.tables?.Localizable ?? []) {
      if (!s.key.trim()) continue;
      inCode.add(s.key);
      if (extension) own[extension].add(s.key);
    }
  }
  const code = sources.map((f) => readFileSync(f, "utf8")).join("\n");
  // words of a table ("Fare optimizer"), which the code hands to AppText.string: those the web app has too are found here,
  // others are written as `LocalizedStringKey` or `String(localized:)`
  for (const [, s] of code.replace(/^\s*\/\/.*$/gm, "").matchAll(/"((?:[^"\\\n])+)"/g))
    if (/^\p{Lu}|\p{L} \p{L}/u.test(s) && !same(s) && !catalog.strings[s] && LANGS.every((l) => fromWeb(l, s) != null)) catalog.strings[s] = {};
  let added = 0, removed = 0;
  for (const k of Object.keys(catalog.strings)) {
    if (inCode.has(k)) continue;
    if (code.includes(JSON.stringify(k))) catalog.strings[k].extractionState = "manual";
    else { delete catalog.strings[k]; removed++; }
  }
  for (const k of inCode) {
    if (!catalog.strings[k]) { catalog.strings[k] = {}; added++; }
    const e = catalog.strings[k], f = forms(k);
    delete e.extractionState;
    if (f) (e.localizations ??= {}).en = plural(f);
    else delete e.localizations?.en;
  }
  for (const [k, e] of Object.entries(catalog.strings)) {
    const f = forms(k);
    for (const l of LANGS) {
      const have = e.localizations?.[l];
      if (have && !(f && have.stringUnit)) continue;
      const other = fromWeb(l, k) ?? have?.stringUnit?.value, one = f && fromWeb(l, f.one);
      if (other && (!f || one)) (e.localizations ??= {})[l] = f ? plural({ one, other }) : unit(other);
    }
  }
  save();
  for (const x of EXTENSIONS) writeExtension(x, own[x]);
  // (a text that counts reads "1 events" without a form for one)
  for (const [k, e] of Object.entries(catalog.strings))
    if (forms(k)) for (const l of LANGS) if (e.localizations?.[l]?.stringUnit) console.log(`${l}: no form for one: ${k}`);
  console.log(`${Object.keys(catalog.strings).length} texts, ${added} new, ${removed} gone; without a translation: ` + LANGS.map((l) => `${l} ${missing(l).length}`).join(", "));
}

if (args[0] === "--missing") showMissing(args[1]);
else if (args[0] === "--add") add(args[1]);
else sync();
