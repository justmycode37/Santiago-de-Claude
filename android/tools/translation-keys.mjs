// Build a static allowlist of English UI labels and numbered templates for native Android's opt-in machine-translation
// fallback (<assets>/translation-keys.json).
//
//   import { bundleTranslationKeys } from './translation-keys.mjs';
//   bundleTranslationKeys('/abs/path/to/repo', '/abs/path/to/android/app/build/santiagoAssets');
//
// Only compile-time English UI strings extracted from our Kotlin sources (`tr("literal")`, UI label wrappers, and
// static UI label tables) and the curated web translation keys (`src/i18n/*.json`, `src/places.ts` categories) enter
// this file. Interpolated Kotlin templates, URLs, identifiers, SVG path data, stop/place datasets, and dynamic text
// are strictly excluded so the Android client can enforce a static allowlist before any network translation call.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const LETTER_RE = /\p{L}/u;
const NUM_MASK_RE = /(?<![\p{L}\d{])\d+(?:[.,:'’]\d+)*(?![\p{L}\d}])/gu;
const PLACEHOLDER_RE = /\{\d+\}/g;
const UNITS_RE = /(?<![\p{L}])(?:m|km|min|h|s|CHF|kg|kWh|km\/h)(?![\p{L}])/gu;
const CODE_ONLY_RE = /^[\p{Lu}\d{}\s·/-]{1,8}$/u;
const URL_SCHEME_RE = /^[a-z][a-z0-9+.-]*:\/\//i;
const SVG_PATH_RE = /^[Mm]\s*-?\d[\d\s.,eE+-LlHhVvCcSsQqTtAaZz]*$/;
const HEX_COLOR_RE = /^#[0-9a-f]{3,8}$/i;
const SNAKE_TOKEN_RE = /^[a-z0-9]+_[a-z0-9_]+$/;
const INTERNAL_ID_RE = /^(?:app\.omniroute\.|santiago\.|kante\.|st:|ch:1:sloid:|saved-[a-z0-9-]+|search-history-v\d+|app-(?:settings|language|extensions|translations)|ic_[a-z0-9_]+|follow-(?:live|alerts)|Europe\/Zurich|HH:mm)$/;

// Calls whose specified argument indices (or named parameter) pass static UI text to `tr(...)` or `Planner.tell(...)`.
const CALL_SPECS = new Map([
  ['tr', { indices: [0], names: ['english'] }],
  ['phrase', { indices: [0], names: ['pattern'] }],
  ['farePhrase', { indices: [0], names: ['pattern'] }],
  ['trf', { indices: [0], names: ['english'] }],
  ['Section', { indices: [0], names: ['name'] }],
  ['Pending', { indices: [0], names: ['message'] }],
  ['Notice', { indices: [0, 1], names: ['message', 'link'] }],
  ['Toggle', { indices: [0, 2], names: ['title', 'detail'] }],
  ['RangeOption', { indices: [0], names: ['title'] }],
  ['ActionIcon', { indices: [1], names: ['label'] }],
  ['ForYouSwitch', { indices: [0, 1], names: ['title', 'note'] }],
  ['PlaceGroup', { indices: [1, 4], names: ['label', 'subtitle'] }],
  ['PlaceLine', { indices: [0], names: ['label'] }],
  ['tell', { indices: [0], names: ['text'] }],
  ['translate', { indices: [0], names: ['english', 'text'] }],
  ['translateMessage', { indices: [0], names: ['english', 'text'] }],
]);

// Named declarations whose static string literals are UI labels later passed to `tr(variable)`.
const STATIC_UI_FUNS = new Set([
  'readable', 'toggleReminder', 'quayNounKey', 'quayAccessKey', 'occupancyWordKey',
  'modeName', 'platformName', 'liftKind', 'spotKind', 'gradeName', 'gradeHint', 'optionName',
]);
const STATIC_UI_VALS = new Set([
  'WORDS', 'HIKE_ATTRIBUTION', 'HIKE_GPX_NOTE', 'DEFAULT_COST', 'DEFAULT_ATTENDANCE', 'BUILTIN_STATIC_UI_KEYS',
]);
const STATIC_MAP_VALUE_VALS = new Set([
  'addonNames', 'descriptions', 'wheelchair', 'access',
]);

// Static templates matching dynamic numeric messages in SystemActions.kt (`Reminder set for $time`).
const EXTRA_STATIC_TEMPLATES = [
  'Reminder set for {1}',
  'Reminder set for around {1}',
];

function isIdentStart(ch) {
  return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch === '_';
}

function isIdentPart(ch) {
  return isIdentStart(ch) || (ch >= '0' && ch <= '9');
}

function isUnitsOrCodeOnly(text) {
  const masked = text.replace(NUM_MASK_RE, '{1}');
  const stripped = masked.replace(PLACEHOLDER_RE, '').replace(UNITS_RE, '');
  if (!LETTER_RE.test(stripped)) return true;
  return CODE_ONLY_RE.test(masked);
}

/** True when `raw` is a valid, safe static UI label or `{1}` template eligible for the allowlist. */
export function isAllowlistedUiKey(raw) {
  if (typeof raw !== 'string') return false;
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > 400) return false;
  if (!LETTER_RE.test(trimmed)) return false;
  if (URL_SCHEME_RE.test(trimmed) || trimmed.startsWith('mailto:') || trimmed.startsWith('tel:') || trimmed.startsWith('geo:')) return false;
  if (HEX_COLOR_RE.test(trimmed) || SVG_PATH_RE.test(trimmed) || SNAKE_TOKEN_RE.test(trimmed) || INTERNAL_ID_RE.test(trimmed)) return false;
  if (trimmed.includes('${') || /\$[A-Za-z_]/.test(trimmed)) return false;
  if (isUnitsOrCodeOnly(trimmed)) return false;
  return true;
}

/**
 * Tokenise Kotlin source, stripping line and nested block comments and recursing into `${...}` template expressions
 * so calls like `"${tr("Last live update")} $stamp"` emit `tr("Last live update")` as code tokens while marking the
 * outer string as interpolated (`interpolated: true`).
 */
export function tokenizeKotlin(source) {
  const tokens = [];
  const n = source.length;
  let i = 0;

  function lexCode(stopAtBrace) {
    let braceDepth = 0;
    while (i < n) {
      const ch = source[i];
      const next = source[i + 1];

      // Whitespace
      if (ch === ' ' || ch === '\t' || ch === '\r' || ch === '\n') {
        i++;
        continue;
      }
      // Line comment
      if (ch === '/' && next === '/') {
        i += 2;
        while (i < n && source[i] !== '\n') i++;
        continue;
      }
      // Nested block comment
      if (ch === '/' && next === '*') {
        i += 2;
        let depth = 1;
        while (i < n && depth > 0) {
          if (source[i] === '/' && source[i + 1] === '*') { depth++; i += 2; }
          else if (source[i] === '*' && source[i + 1] === '/') { depth--; i += 2; }
          else i++;
        }
        continue;
      }
      // Character literal
      if (ch === "'") {
        i++;
        while (i < n && source[i] !== "'" && source[i] !== '\n') {
          if (source[i] === '\\') i += 2;
          else i++;
        }
        if (i < n && source[i] === "'") i++;
        continue;
      }
      // Raw triple-quoted string `"""..."""`
      if (ch === '"' && next === '"' && source[i + 2] === '"') {
        i += 3;
        let value = '';
        let interpolated = false;
        while (i < n) {
          if (source[i] === '"' && source[i + 1] === '"' && source[i + 2] === '"' && source[i + 3] !== '"') {
            i += 3;
            break;
          }
          if (source[i] === '$' && source[i + 1] === '{') {
            interpolated = true;
            i += 2;
            lexCode(true);
            continue;
          }
          if (source[i] === '$' && isIdentStart(source[i + 1] || '')) {
            interpolated = true;
          }
          value += source[i++];
        }
        tokens.push({ type: 'string', value, interpolated });
        continue;
      }
      // Standard string `"..."`
      if (ch === '"') {
        i++;
        let value = '';
        let interpolated = false;
        while (i < n && source[i] !== '"' && source[i] !== '\n') {
          if (source[i] === '\\') {
            const esc = source[i + 1];
            if (esc === 'n') { value += '\n'; i += 2; }
            else if (esc === 'r') { value += '\r'; i += 2; }
            else if (esc === 't') { value += '\t'; i += 2; }
            else if (esc === '"') { value += '"'; i += 2; }
            else if (esc === "'") { value += "'"; i += 2; }
            else if (esc === '\\') { value += '\\'; i += 2; }
            else if (esc === '$') { value += '$'; i += 2; }
            else if (esc === 'u' && /^[0-9a-fA-F]{4}$/.test(source.slice(i + 2, i + 6))) {
              value += String.fromCharCode(parseInt(source.slice(i + 2, i + 6), 16));
              i += 6;
            } else {
              value += esc || '';
              i += 2;
            }
            continue;
          }
          if (source[i] === '$' && source[i + 1] === '{') {
            interpolated = true;
            i += 2;
            lexCode(true);
            continue;
          }
          if (source[i] === '$' && isIdentStart(source[i + 1] || '')) {
            interpolated = true;
          }
          value += source[i++];
        }
        if (i < n && source[i] === '"') i++;
        tokens.push({ type: 'string', value, interpolated });
        continue;
      }
      // Backticked identifier `` `fun name` ``
      if (ch === '`') {
        i++;
        let ident = '';
        while (i < n && source[i] !== '`' && source[i] !== '\n') ident += source[i++];
        if (i < n && source[i] === '`') i++;
        tokens.push({ type: 'ident', value: ident });
        continue;
      }
      // Standard identifier
      if (isIdentStart(ch)) {
        const start = i++;
        while (i < n && isIdentPart(source[i])) i++;
        tokens.push({ type: 'ident', value: source.slice(start, i) });
        continue;
      }
      // Template brace tracking
      if (ch === '{') {
        braceDepth++;
        tokens.push({ type: 'punct', value: '{' });
        i++;
        continue;
      }
      if (ch === '}') {
        if (stopAtBrace && braceDepth === 0) {
          i++;
          return;
        }
        if (braceDepth > 0) braceDepth--;
        tokens.push({ type: 'punct', value: '}' });
        i++;
        continue;
      }
      if ('()[],:='.includes(ch)) {
        tokens.push({ type: 'punct', value: ch });
        i++;
        continue;
      }
      if (ch === '-' && next === '>') {
        tokens.push({ type: 'punct', value: '->' });
        i += 2;
        continue;
      }
      i++;
    }
  }

  lexCode(false);
  return tokens;
}

/** Split top-level arguments inside `tokens[openParenIndex + 1 .. closeParenIndex - 1]`. */
function parseCallArguments(tokens, openParenIndex) {
  let depthParen = 1;
  let depthBrace = 0;
  let depthBracket = 0;
  const args = [];
  let current = [];
  let k = openParenIndex + 1;
  while (k < tokens.length && depthParen > 0) {
    const t = tokens[k];
    if (t.type === 'punct') {
      if (t.value === '(') depthParen++;
      else if (t.value === ')') {
        depthParen--;
        if (depthParen === 0) break;
      } else if (t.value === '{') depthBrace++;
      else if (t.value === '}') depthBrace = Math.max(0, depthBrace - 1);
      else if (t.value === '[') depthBracket++;
      else if (t.value === ']') depthBracket = Math.max(0, depthBracket - 1);
      else if (t.value === ',' && depthParen === 1 && depthBrace === 0 && depthBracket === 0) {
        args.push(current);
        current = [];
        k++;
        continue;
      }
    }
    current.push(t);
    k++;
  }
  if (current.length > 0) args.push(current);
  return { args, closeIndex: k };
}

function addReturnStrings(body, out) {
  const skipCalls = new Set(['ofPattern', 'of', 'putString', 'putLong', 'putBoolean', 'putInt', 'getSharedPreferences']);
  for (let i = 0; i < body.length; i++) {
    const tok = body[i];
    if (tok.type === 'ident' && skipCalls.has(tok.value) && body[i + 1]?.value === '(') {
      const { closeIndex } = parseCallArguments(body, i + 1);
      i = closeIndex;
      continue;
    }
    if (tok.type !== 'string' || tok.interpolated || !isAllowlistedUiKey(tok.value)) continue;
    // Skip `when` match arms on the left of `->`, e.g. `"chair_lift", "gondola" -> "Gondola"`
    let k = i + 1;
    while (k < body.length && (body[k].type === 'string' || (body[k].type === 'punct' && body[k].value === ','))) k++;
    if (body[k]?.type === 'punct' && body[k].value === '->') continue;
    out.add(tok.value.trim());
  }
}

function addPlainStrings(slice, out) {
  for (const tok of slice) {
    if (tok.type === 'string' && !tok.interpolated && isAllowlistedUiKey(tok.value)) {
      out.add(tok.value.trim());
    }
  }
}

function collectBalancedBody(tokens, startIndex, openPunct, closePunct) {
  let depth = 1;
  const body = [];
  let k = startIndex + 1;
  while (k < tokens.length && depth > 0) {
    const t = tokens[k];
    if (t.type === 'punct') {
      if (t.value === openPunct) depth++;
      else if (t.value === closePunct) {
        depth--;
        if (depth === 0) break;
      }
    }
    body.push(t);
    k++;
  }
  return { body, endIndex: k };
}

/** Extract static English UI strings from one Kotlin source file's text. */
export function extractKotlinTranslationLiterals(source) {
  const out = new Set();
  const tokens = tokenizeKotlin(source);

  for (let i = 0; i < tokens.length; i++) {
    const tok = tokens[i];
    if (tok.type !== 'ident') continue;

    // 1. Direct calls: tr(...), phrase(...), Section(...), Toggle(...), ActionIcon(...), tell(...), etc.
    const spec = CALL_SPECS.get(tok.value);
    if (spec && tokens[i + 1]?.type === 'punct' && tokens[i + 1].value === '(') {
      // Skip function declarations: `fun tr(...)`
      const prev = tokens[i - 1];
      if (prev?.type === 'ident' && prev.value === 'fun') continue;

      const { args } = parseCallArguments(tokens, i + 1);
      args.forEach((argTokens, idx) => {
        const named = argTokens[0]?.type === 'ident' && argTokens[1]?.type === 'punct' && argTokens[1].value === '='
          ? argTokens[0].value
          : null;
        const selected = named ? spec.names.includes(named) : spec.indices.includes(idx);
        if (selected) addPlainStrings(named ? argTokens.slice(2) : argTokens, out);
      });
    }

    // 2. Static UI helper functions: `fun modeName(...) = when ...` / `fun IOException.readable() = ...`
    if (tok.value === 'fun') {
      // Find function name (supports receiver types like `fun Context.toggleReminder(...)`)
      let fnIdx = i + 1;
      while (fnIdx < tokens.length && !(tokens[fnIdx].type === 'punct' && tokens[fnIdx].value === '(')) fnIdx++;
      const fnTok = tokens[fnIdx - 1];
      if (fnTok?.type === 'ident' && STATIC_UI_FUNS.has(fnTok.value)) {
        const { closeIndex } = parseCallArguments(tokens, fnIdx);
        let bodyStart = closeIndex + 1;
        while (bodyStart < tokens.length) {
          const bt = tokens[bodyStart];
          if (bt.type === 'punct' && bt.value === '{') {
            const { body } = collectBalancedBody(tokens, bodyStart, '{', '}');
            addReturnStrings(body, out);
            break;
          }
          if (bt.type === 'punct' && bt.value === '=') {
            // Expression-body function (typically `= when (...) { ... }`)
            let k = bodyStart + 1;
            while (k < tokens.length && !(tokens[k].type === 'punct' && tokens[k].value === '{')) {
              if (tokens[k].type === 'ident' && (tokens[k].value === 'fun' || tokens[k].value === 'val' || tokens[k].value === 'class')) break;
              k++;
            }
            if (tokens[k]?.type === 'punct' && tokens[k].value === '{') {
              const { body } = collectBalancedBody(tokens, k, '{', '}');
              addReturnStrings(body, out);
            }
            break;
          }
          bodyStart++;
        }
      }
    }

    // 3. Static UI value/constant declarations (`val WORDS = listOf(...)`, `const val HIKE_ATTRIBUTION = "..."`, `val addonNames = linkedMapOf(...)`)
    if (tok.value === 'val' && tokens[i + 1]?.type === 'ident') {
      const name = tokens[i + 1].value;
      if (STATIC_UI_VALS.has(name)) {
        let eq = i + 2;
        while (eq < tokens.length && !(tokens[eq].type === 'punct' && tokens[eq].value === '=')) eq++;
        if (tokens[eq + 1]?.type === 'string') {
          addPlainStrings([tokens[eq + 1]], out);
        } else if (tokens[eq + 1]?.type === 'ident' && tokens[eq + 2]?.value === '(') {
          const { args } = parseCallArguments(tokens, eq + 2);
          args.forEach(a => addPlainStrings(a, out));
        }
      } else if (STATIC_MAP_VALUE_VALS.has(name)) {
        let eq = i + 2;
        while (eq < tokens.length && !(tokens[eq].type === 'punct' && tokens[eq].value === '=')) eq++;
        if (tokens[eq + 1]?.type === 'ident' && tokens[eq + 2]?.value === '(') {
          const { args } = parseCallArguments(tokens, eq + 2);
          for (const pairTokens of args) {
            const toIdx = pairTokens.findIndex(t => t.type === 'ident' && t.value === 'to');
            if (toIdx >= 0) addPlainStrings(pairTokens.slice(toIdx + 1), out);
          }
        }
      }
    }

    // 4. Known UI enums (`enum class EventKind`, `enum class RouteKind`)
    if (tok.value === 'enum' && tokens[i + 1]?.value === 'class' && tokens[i + 2]?.type === 'ident') {
      const enumName = tokens[i + 2].value;
      if (enumName === 'EventKind' || enumName === 'RouteKind') {
        const labelIdx = enumName === 'EventKind' ? 1 : 0;
        let brace = i + 3;
        while (brace < tokens.length && !(tokens[brace].type === 'punct' && tokens[brace].value === '{')) brace++;
        if (brace < tokens.length) {
          const { body } = collectBalancedBody(tokens, brace, '{', '}');
          for (let j = 0; j < body.length; j++) {
            if (body[j].type === 'ident' && body[j + 1]?.type === 'punct' && body[j + 1].value === '(') {
              const { args } = parseCallArguments(body, j + 1);
              if (args[labelIdx]) addPlainStrings(args[labelIdx], out);
            }
          }
        }
      }
    }
  }

  return Array.from(out).sort();
}

function listKotlinFiles(dir) {
  if (!fs.existsSync(dir)) return [];
  const results = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) results.push(...listKotlinFiles(full));
    else if (entry.isFile() && entry.name.endsWith('.kt')) results.push(full);
  }
  return results.sort();
}

function readCategoryLabels(root) {
  const placesFile = path.join(root, 'src', 'places.ts');
  if (!fs.existsSync(placesFile)) return [];
  const source = fs.readFileSync(placesFile, 'utf8');
  const match = source.match(/export const CATEGORIES = (\[[\s\S]*?\n\]);/);
  if (!match) return [];
  const categories = vm.runInNewContext('(' + match[1] + ')', {}, { timeout: 1000 });
  return Array.isArray(categories) ? categories.map(c => c?.label).filter(isAllowlistedUiKey).map(s => s.trim()) : [];
}

/**
 * Collect the deduplicated, sorted static translation key allowlist from `root` without writing files.
 * @param {string} root absolute path of the repository root
 */
export function collectTranslationKeys(root) {
  if (!path.isAbsolute(root)) throw new Error('translation-keys: root must be an absolute path');

  const dictKeys = new Set();
  const i18nDir = path.join(root, 'src', 'i18n');
  for (const lang of ['de', 'fr', 'it']) {
    const file = path.join(i18nDir, `${lang}.json`);
    if (!fs.existsSync(file)) throw new Error(`translation-keys: missing ${file}`);
    const parsed = JSON.parse(fs.readFileSync(file, 'utf8'));
    for (const key of Object.keys(parsed)) {
      if (isAllowlistedUiKey(key)) dictKeys.add(key.trim());
    }
  }
  for (const label of readCategoryLabels(root)) dictKeys.add(label);

  const kotlinKeys = new Set();
  const kotlinRoot = path.join(root, 'android', 'app', 'src', 'main', 'kotlin');
  const ktFiles = listKotlinFiles(kotlinRoot);
  if (ktFiles.length === 0) throw new Error(`translation-keys: no Kotlin files found under ${kotlinRoot}`);
  for (const file of ktFiles) {
    const source = fs.readFileSync(file, 'utf8');
    for (const literal of extractKotlinTranslationLiterals(source)) {
      kotlinKeys.add(literal);
    }
  }
  for (const extra of EXTRA_STATIC_TEMPLATES) {
    if (isAllowlistedUiKey(extra)) kotlinKeys.add(extra);
  }

  const all = new Set([...dictKeys, ...kotlinKeys]);
  const keys = Array.from(all).sort();
  if (keys.length < 200) {
    throw new Error(`translation-keys: only ${keys.length} keys extracted; expected full UI dictionary and Kotlin sources`);
  }
  return {
    keys,
    fromKotlin: kotlinKeys.size,
    fromDictionaries: dictKeys.size,
  };
}

/**
 * Generate `<assets>/translation-keys.json` containing the sorted static allowlist of translatable English UI labels.
 * @param {string} root absolute path of the repository root
 * @param {string} assets absolute path of the generated Android asset root
 * @returns {{ keys: number, fromKotlin: number, fromDictionaries: number, file: string, bytes: number }}
 */
export function bundleTranslationKeys(root, assets) {
  if (!path.isAbsolute(root) || !path.isAbsolute(assets)) {
    throw new Error('translation-keys: root and assets must be absolute paths');
  }
  const { keys, fromKotlin, fromDictionaries } = collectTranslationKeys(root);
  const file = path.join(assets, 'translation-keys.json');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const json = JSON.stringify(keys);
  fs.writeFileSync(file, json);
  return {
    keys: keys.length,
    fromKotlin,
    fromDictionaries,
    file,
    bytes: Buffer.byteLength(json),
  };
}

// node translation-keys.mjs <root> <assets>
if (import.meta.url === new URL(process.argv[1] || '', 'file:///').href || process.argv[1]?.endsWith('translation-keys.mjs')) {
  if (process.argv.length === 4) {
    console.log(bundleTranslationKeys(path.resolve(process.argv[2]), path.resolve(process.argv[3])));
  }
}
