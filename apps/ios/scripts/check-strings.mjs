// The rules of the app's translations, checked over the whole catalog (Localizable.xcstrings):
//
//   node scripts/check-strings.mjs [file]      lists what breaks one, with the text; fails if anything does
//
//   new             a text of the code that is not in the catalog yet (build, then build-string-catalog.mjs); also one with values and one
//                   handed on by a function of the app's (swift-texts.mjs). Whether a value is "%@" or "%lld", only the compiler knows.
//   list            app-strings.json (what the other languages are made from) has other texts than the catalog
//   order           a line of parts ("IC 1 · Platform 7", "7 → 5") in Text(verbatim:): Text(line:) or PartsText keeps its order in Arabic,
//                   outside the app TripNowWords.line
//   kind            what a place on the map is called (apps/web/src/map-layers.ts) is not in the catalog
//   untranslated    a text without German, French or Italian (or without its form for one or for many)
//   values          a value to fill in ("%@", "%lld") missing, one too many, or of another kind at its place
//   German          says Sie, never du; Swiss spelling (ss) and the app's words (Billett, Velo, Lift, Add-on, Anlass …)
//   French          says vous; a space before ? ! : ; and inside « »
//   Italian         says tu: "Tocca la mappa", not "Toccare la mappa" (the directions of a walk and questions do: "Svoltare a destra")
//
// Part of scripts/test-logic.sh. What it finds is put right with `build-string-catalog.mjs --add`.
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { LANGS, same, values } from './strings.mjs';
import { shape, texts, VALUE } from './swift-texts.mjs';

const word = (...w) => new RegExp(`(?<!\\p{L})(?:${w.join('|')})(?!\\p{L})`, 'u');
const start = '(?:^|[.!?:;–·«(] ?|, |(?<!\\p{L})(?:oder|und|dann|jetzt) )';

const RULES = {
  de: [
    ['du', word('[Dd]u', '[Dd]ir', '[Dd]ich', '[Dd]ein(?:e[rsmn]?)?', '[Ee]uch', '[Ee]uer', '[Ee]ure[rsmn]?')],
    [
      'du',
      word(
        '[Hh]ast',
        '[Bb]ist',
        '[Kk]annst',
        '[Mm]öchtest',
        '[Ww]illst',
        '[Ss]iehst',
        '[Mm]usst',
        '[Ss]ollst',
        '[Dd]arfst',
        '[Ww]irst',
        '[Gg]ehst',
        '[Bb]rauchst',
      ),
    ],
    // (told to do something: at the start of a sentence or after "oder"; the nouns among them only in small letters)
    [
      'du',
      new RegExp(
        `${start}(?:[Gg]ib|[Pp]rüfe|[Vv]ersuche|[Ss]chliesse|[Bb]ewege|[Ss]chalte|[Tt]ippe|[Ww]ähle|[Vv]erschiebe|[Zz]oome|[Zz]eig|[Ll]ass|[Gg]ehe?|[Nn]imm|[Vv]ergleiche|[Ll]ies|[Ss]chaue?|[Ss]teige?|[Ww]arte|[Öö]ffne|[Ll]ade|[Rr]ichte|[Ss]ieh|[Ff]üge|[Dd]rücke?|[Zz]iehe?|[Ff]olge|[Aa]ktiviere|[Ee]rlaube|[Ee]ntferne|[Ss]canne|[Dd]rehe?|[Mm]elde|[Ss]peichere|[Ii]mportiere|[Ll]ösche|[Ää]ndere|[Ss]tarte|suche|halte|plane|teile|frage?|setze|stelle)(?!\\p{L})(?! ich)`,
        'u',
      ),
    ],
    ['ß', /ß/],
    ['quotes', /[„“”]/],
    [
      'word',
      word(
        'Fahrkarten?',
        'Fahrscheine?',
        'Tickets?',
        'Bahnsteige?',
        'Fahrr[aä]d(?:er)?',
        'Strassenbahn(?:en)?',
        'Aufz[uü]ge?',
        'Erweiterung(?:en)?',
        'Events?',
        'Krankenh[aä]us(?:er)?',
        'Gehsteige?',
        'Stockwerke?',
      ),
    ],
  ],
  fr: [
    ['tu', word('[Tt]u', '[Tt]oi', '[Tt]on', '[Tt]es', '[Tt]a')],
    ['space', /[^\s](?:[?!;»](?!\p{L})|:(?=\s|$))|«\S/u],
  ],
  it: [
    // (told to do something in the app, at the start of a sentence; "Cancellare i viaggi?" asks)
    [
      'infinitive',
      new RegExp(
        `(?:^|[.!:;·(] ?|, (?:o|e|poi|oppure) |(?<!\\p{L})(?:oppure|poi) )(?:Aggiunger|Consentir|Verificar|Controllar|Attivar|Confermar|Conservar|Inserir|Esplorar|Scaricar|Tornar|Aprir|Puntar|Sceglier|Selezionar|Preferir|Toccar|Riprovar|Provar|Ruotar|Rimuover(?=n)|Continuar|Cercar|Avvicinar|Guardar|Registrar|Usar|Impostar|Tener(?=e premuto))(?:e|[lnsc][aeio]|gliel[aeio])(?!\\p{L})(?![^.!?]*\\?)`,
        'iu',
      ),
    ],
  ],
};

/** From `at` to the bracket that closes the call; the brackets in a text count too, as those of a value filled in come in pairs. */
function argument(code, at) {
  let end = at;
  for (let depth = 1; end < code.length; end++)
    if ((depth += code[end] === '(' ? 1 : code[end] === ')' ? -1 : 0) === 0) break;
  return code.slice(at, end);
}

const app = join(dirname(fileURLToPath(import.meta.url)), '../Santiago'),
  file = process.argv[2] ?? join(app, 'Resources/Localizable.xcstrings');
const { strings } = JSON.parse(readFileSync(file, 'utf8')),
  found = new Set();
for (const [key, entry] of Object.entries(strings)) {
  if (same(key)) continue;
  const want = values(key);
  for (const l of LANGS) {
    const t = entry.localizations?.[l],
      many = t?.variations?.plural;
    const forms = many
      ? { one: many.one?.stringUnit?.value, other: many.other?.stringUnit?.value }
      : { other: t?.stringUnit?.value };
    if (Object.values(forms).some((f) => !f)) {
      found.add(`${l} untranslated: ${JSON.stringify(key)}`);
      continue;
    }
    for (const [form, text] of Object.entries(forms)) {
      const has = values(text);
      // ("one stop" may leave its number out)
      if (String(has) !== String(want) && !(form === 'one' && !has.length && want.length === 1))
        found.add(`${l} values: ${JSON.stringify(key)} → ${text}`);
      for (const [name, rule] of RULES[l])
        if (rule.test(text)) found.add(`${l} ${name}: ${JSON.stringify(key)} → ${text}`);
    }
  }
}
if (!process.argv[2]) {
  const list = new Set(
    JSON.parse(readFileSync(join(app, 'Resources/Data/Strings/app-strings.json'), 'utf8')).map((e) => e.key),
  );
  for (const k of list) if (!strings[k]) found.add(`list: ${JSON.stringify(k)} is not in the catalog any more`);
  for (const k of Object.keys(strings))
    if (!list.has(k) && !same(k)) found.add(`list: ${JSON.stringify(k)} is missing`);
  const layers = readFileSync(join(app, '../../web/src/map-layers.ts'), 'utf8'),
    more = layers.match(/const LABELS[^{]*\{([^}]*)\}/)?.[1] ?? '';
  const kinds = [...layers.matchAll(/\w=\d:([^|']+)/g), ...more.matchAll(/: '([^']+)'/g)].map((m) => m[1]);
  if (kinds.length < 100)
    found.add('kind: apps/web/src/map-layers.ts is written in another way than this script reads');
  for (const k of kinds) if (!strings[k]) found.add(`kind: ${JSON.stringify(k)}`);
  // (what stands outside the app has its texts in the app's catalog too)
  const known = new Set(Object.keys(strings).map(shape)),
    sources = [
      'Santiago',
      'SantiagoShared',
      'SantiagoWidgets',
      'SantiagoShare',
      'SantiagoWatch',
      'SantiagoWatchWidgets',
    ].flatMap((d) =>
      readdirSync(join(app, '..', d), { recursive: true, encoding: 'utf8' })
        .filter((f) => f.endsWith('.swift') && !/\bGenerated\b/.test(f))
        .map((f) => ({
          file: `${d}/${f.replaceAll('\\', '/')}`,
          code: readFileSync(join(app, '..', d, f), 'utf8').replaceAll('\r\n', '\n'),
        })),
    );
  for (const { text, file, line } of texts(sources))
    if (!known.has(text) && !same(text.replaceAll(VALUE, '%@')))
      found.add(`new: ${JSON.stringify(text).replaceAll('\\u0001', '\\(…)')} (${file}:${line})`);
  for (const { file: f, code: swift } of sources) {
    const code = swift.replace(/^[ \t]*\/\/.*$/gm, '');
    // (only what is put together on the spot; a dot alone is no line, and VoiceOver reads without an order on the screen)
    for (const m of code.matchAll(/(?<!\baccessibility\w*\()\bText\(\s*verbatim: /g)) {
      const s = argument(code, m.index + m[0].length);
      if (/· |→ /.test(s) && !/^\w+\.line\(/.test(s) && !/^"(?:\\u\{A0\}| )?· "$/.test(s))
        found.add(`order: Text(verbatim: ${s}) (${f}:${code.slice(0, m.index).split('\n').length})`);
    }
  }
}
for (const line of found) console.log(line);
console.log(`${Object.keys(strings).length} texts, ${found.size} to put right`);
process.exitCode = found.size ? 1 : 0;
