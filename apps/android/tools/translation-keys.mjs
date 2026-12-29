// Build a static allowlist of English UI labels and numbered templates for native Android's opt-in machine-translation
// fallback (<assets>/translation-keys.json).
//
//   import { bundleTranslationKeys } from './translation-keys.mjs';
//   bundleTranslationKeys('/abs/path/to/repo', '/abs/path/to/android/app/build/santiagoAssets');
//
// Only compile-time English UI strings extracted from our Kotlin sources (`tr("literal")`, UI label wrappers, and
// static UI label tables) and the curated web translation keys (`shared/i18n/*.json`, `apps/web/src/places.ts` categories) enter
// this file. Interpolated Kotlin templates, URLs, identifiers, SVG path data, stop/place datasets, and dynamic text
// are strictly excluded so the Android client can enforce a static allowlist before any network translation call.
import fs from 'node:fs';
import path from 'node:path';
import { webValue } from './web-source.mjs';

const LETTER_RE = /\p{L}/u;
const NUM_MASK_RE = /(?<![\p{L}\d{])\d+(?:[.,:'’]\d+)*(?![\p{L}\d}])/gu;
const PLACEHOLDER_RE = /\{\d+\}/g;
const UNITS_RE = /(?<![\p{L}])(?:m|km|min|h|s|CHF|kg|kWh|km\/h)(?![\p{L}])/gu;
const CODE_ONLY_RE = /^[\p{Lu}\d{}\s·/-]{1,8}$/u;
const URL_SCHEME_RE = /^[a-z][a-z0-9+.-]*:\/\//i;
const SVG_PATH_RE = /^[Mm]\s*-?\d[\d\s.,eE+-LlHhVvCcSsQqTtAaZz]*$/;
const HEX_COLOR_RE = /^#[0-9a-f]{3,8}$/i;
const SNAKE_TOKEN_RE = /^[a-z0-9]+_[a-z0-9_]+$/;
const INTERNAL_ID_RE =
  /^(?:app\.omniroute\.|santiago\.|kante\.|st:|ch:1:sloid:|saved-[a-z0-9-]+|search-history-v\d+|app-(?:settings|language|extensions|translations)|ic_[a-z0-9_]+|follow-(?:live|alerts)|Europe\/Zurich|HH:mm)$/;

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
  // Journey alerts and walk steps carry static English text that the journey screens show with `tr(alert.text)`.
  ['setText', { indices: [0], names: [] }],
]);

// Named declarations whose static string literals are UI labels later passed to `tr(variable)`.
const STATIC_UI_FUNS = new Set([
  'readable',
  'toggleReminder',
  'quayNounKey',
  'quayAccessKey',
  'occupancyWordKey',
  'modeName',
  'platformName',
  'liftKind',
  'spotKind',
  'gradeName',
  'gradeHint',
  'optionName',
]);
const STATIC_UI_VALS = new Set([
  // `labels` / `notes`: walking pace names and notes in intro/IntroFlow.kt (`SpeedChoice` -> `tr(speed.label)`).
  'labels',
  'notes',
  'WORDS',
  'HIKE_ATTRIBUTION',
  'HIKE_GPX_NOTE',
  'DEFAULT_COST',
  'DEFAULT_ATTENDANCE',
  'BUILTIN_STATIC_UI_KEYS',
]);
const STATIC_MAP_VALUE_VALS = new Set([
  'addonNames',
  'descriptions',
  'wheelchair',
  'access',
  // ui/TravelOptions.kt: `"cableway" to ("Cableway" to icon)`, shown through `Toggle(labels.first, ...)`.
  'modeTitles',
]);

// Static templates matching dynamic numeric messages in SystemActions.kt (`Reminder set for $time`).
const EXTRA_STATIC_TEMPLATES = ['Reminder set for {1}', 'Reminder set for around {1}'];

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
  if (
    URL_SCHEME_RE.test(trimmed) ||
    trimmed.startsWith('mailto:') ||
    trimmed.startsWith('tel:') ||
    trimmed.startsWith('geo:')
  )
    return false;
  if (/^(?:ch:\d+:sloid:|st:)\S/.test(trimmed)) return false;
  if (
    HEX_COLOR_RE.test(trimmed) ||
    SVG_PATH_RE.test(trimmed) ||
    SNAKE_TOKEN_RE.test(trimmed) ||
    INTERNAL_ID_RE.test(trimmed)
  )
    return false;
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
          if (source[i] === '/' && source[i + 1] === '*') {
            depth++;
            i += 2;
          } else if (source[i] === '*' && source[i + 1] === '/') {
            depth--;
            i += 2;
          } else i++;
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
            if (esc === 'n') {
              value += '\n';
              i += 2;
            } else if (esc === 'r') {
              value += '\r';
              i += 2;
            } else if (esc === 't') {
              value += '\t';
              i += 2;
            } else if (esc === '"') {
              value += '"';
              i += 2;
            } else if (esc === "'") {
              value += "'";
              i += 2;
            } else if (esc === '\\') {
              value += '\\';
              i += 2;
            } else if (esc === '$') {
              value += '$';
              i += 2;
            } else if (esc === 'u' && /^[0-9a-fA-F]{4}$/.test(source.slice(i + 2, i + 6))) {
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
      // Comparisons stay one token, so `a == "x"` / `a != "x"` never read as an assignment `a = "x"`.
      if ('=!<>+-*/'.includes(ch) && next === '=') {
        tokens.push({ type: 'punct', value: ch + '=' });
        i += 2;
        continue;
      }
      if ('()[],:=+'.includes(ch)) {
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
  const skipCalls = new Set([
    'ofPattern',
    'of',
    'putString',
    'putLong',
    'putBoolean',
    'putInt',
    'getSharedPreferences',
  ]);
  for (let i = 0; i < body.length; i++) {
    const tok = body[i];
    if (tok.type === 'ident' && skipCalls.has(tok.value) && body[i + 1]?.value === '(') {
      const { closeIndex } = parseCallArguments(body, i + 1);
      i = closeIndex;
      continue;
    }
    if (tok.type !== 'string' || tok.interpolated || !isAllowlistedUiKey(tok.value)) continue;
    // A string straight after `->` is an arm's result, even when the next arm opens with strings of its own
    // (`"chair_lift" -> "Chair lift"` followed by `"gondola", "mixed_lift" -> "Gondola"`).
    if (isPunct(body[i - 1], '->')) {
      out.add(tok.value.trim());
      continue;
    }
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

const isPunct = (tok, value) => tok?.type === 'punct' && tok.value === value;
const isIdent = (tok, value) => tok?.type === 'ident' && (value === undefined || tok.value === value);

/** Index just past the bracket that closes the one at `openIndex`. */
function skipBalanced(tokens, openIndex) {
  const open = tokens[openIndex].value;
  const close = open === '(' ? ')' : open === '{' ? '}' : ']';
  let depth = 0;
  for (let k = openIndex; k < tokens.length; k++) {
    if (isPunct(tokens[k], open)) depth++;
    else if (isPunct(tokens[k], close) && --depth === 0) return k + 1;
  }
  return tokens.length;
}

function addKey(value, out) {
  if (isAllowlistedUiKey(value)) out.add(value.trim());
}

/**
 * Static UI strings an expression can evaluate to, starting at `tokens[k]`: a literal (or `"a" + "b"` of literals),
 * the branches of `if (...) A else B`, the arms of `when { cond -> A }`, or a parenthesised one of these. Conditions,
 * `when` subjects and match arms, nested call arguments and `"Text " + variable` concatenations are never collected.
 * Returns the index after what it read.
 */
function expressionStrings(tokens, k, out) {
  const tok = tokens[k];
  if (!tok) return k;
  if (tok.type === 'string') {
    let j = k;
    let text = '';
    let dynamic = false;
    for (;;) {
      if (tokens[j]?.type !== 'string') {
        dynamic = true;
        break;
      }
      if (tokens[j].interpolated) dynamic = true;
      text += tokens[j].value;
      j++;
      if (!isPunct(tokens[j], '+')) break;
      j++;
    }
    if (!dynamic) addKey(text, out);
    return j;
  }
  if (isPunct(tok, '(')) {
    const end = skipBalanced(tokens, k);
    const inner = tokens.slice(k + 1, end - 1);
    if (expressionStrings(inner, 0, out) >= inner.length) return end;
    return end;
  }
  // `listOf("Relaxed", "Steady", "Fast")[i]`: every element is a possible value.
  if (isIdent(tok) && /^(?:listOf|arrayOf)$/.test(tok.value) && isPunct(tokens[k + 1], '(')) {
    const end = skipBalanced(tokens, k + 1);
    if (!isPunct(tokens[end], '[')) return k;
    for (const element of parseCallArguments(tokens, k + 1).args) expressionStrings(element, 0, out);
    return skipBalanced(tokens, end);
  }
  if (isIdent(tok, 'if') && isPunct(tokens[k + 1], '(')) {
    let j = branchStrings(tokens, skipBalanced(tokens, k + 1), out);
    if (isIdent(tokens[j], 'else')) j = branchStrings(tokens, j + 1, out);
    return j;
  }
  if (isIdent(tok, 'when')) {
    let j = k + 1;
    if (isPunct(tokens[j], '(')) j = skipBalanced(tokens, j);
    if (!isPunct(tokens[j], '{')) return j;
    const end = skipBalanced(tokens, j);
    let depth = 0;
    for (let m = j + 1; m < end - 1; m++) {
      const t = tokens[m];
      if (t.type === 'punct' && '([{'.includes(t.value)) depth++;
      else if (t.type === 'punct' && ')]}'.includes(t.value)) depth--;
      else if (depth === 0 && isPunct(t, '->')) branchStrings(tokens, m + 1, out);
    }
    return end;
  }
  return k;
}

/** A branch is an expression or a `{ ... }` block whose last statement is a plain literal or `if`/`when`. */
function branchStrings(tokens, k, out) {
  if (!isPunct(tokens[k], '{')) return expressionStrings(tokens, k, out);
  const end = skipBalanced(tokens, k);
  const body = tokens.slice(k + 1, end - 1);
  if (body.length === 1 || (body.length && body.every((t) => t.type === 'string' || isPunct(t, '+')))) {
    expressionStrings(body, 0, out);
  }
  return end;
}

// Simple names that carry no information about where a value comes from.
const OPAQUE_REFERENCES = new Set(['it', 'this', 'first', 'second', 'value', 'key', 'toString', 'orEmpty']);

/** `x`, `a.b.c` or `a!!.b` passed as an argument: returns its last name, or null for anything else. */
function referenceName(argTokens) {
  if (!argTokens.length || !argTokens.every((t) => t.type === 'ident')) return null;
  const name = argTokens[argTokens.length - 1].value;
  return OPAQUE_REFERENCES.has(name) ? null : name;
}

/** Arguments of a call spec, as `[argTokens, selected]` pairs (positional indices or named parameters). */
function selectedArguments(tokens, openParen, spec) {
  const { args } = parseCallArguments(tokens, openParen);
  const picked = [];
  args.forEach((argTokens, idx) => {
    const named = isIdent(argTokens[0]) && isPunct(argTokens[1], '=') ? argTokens[0].value : null;
    if (named ? spec.names.includes(named) : spec.indices.includes(idx))
      picked.push(named ? argTokens.slice(2) : argTokens);
  });
  return picked;
}

/** Calls in this file that pass static UI text: the fixed [CALL_SPECS] plus wrappers derived from the sources. */
function callSpecFor(tokens, i, wrappers) {
  const tok = tokens[i];
  if (!isPunct(tokens[i + 1], '(') || isIdent(tokens[i - 1], 'fun')) return null;
  // `AppLocalization.format("Walk to {1}", ...)` / `AppLocalization.message("...")` (never `"%d".format(x)`).
  if ((tok.value === 'format' || tok.value === 'message') && isIdent(tokens[i - 1], 'AppLocalization')) {
    return { indices: [0], names: tok.value === 'format' ? ['pattern'] : ['english'] };
  }
  return CALL_SPECS.get(tok.value) || wrappers?.get(tok.value) || null;
}

/**
 * Wrapper functions such as `fun DockItem(icon: ImageVector, title: String, ...) { Text(tr(title)) }`: the String
 * parameters a function passes straight to `tr(...)` (or another call spec) become a call spec of their own, so the
 * literal at a call site (`DockItem(icon, "Resume")`) is collected. Function names declared with different shapes in
 * different files are dropped rather than guessed.
 */
export function deriveWrapperSpecs(sources) {
  const found = new Map();
  const conflicting = new Set();
  for (const source of sources) {
    const tokens = tokenizeKotlin(source);
    for (let i = 0; i < tokens.length; i++) {
      if (!isIdent(tokens[i], 'fun')) continue;
      let open = i + 1;
      while (open < tokens.length && !isPunct(tokens[open], '(')) open++;
      const name = tokens[open - 1]?.value;
      if (!name || CALL_SPECS.has(name) || STATIC_UI_FUNS.has(name)) continue;
      const params = parseCallArguments(tokens, open).args.map((arg) => ({
        name: isIdent(arg[0]) && isPunct(arg[1], ':') ? arg[0].value : null,
        string: isIdent(arg[2], 'String') && !isPunct(arg[3], '?') && !isIdent(arg[3], 'List'),
      }));
      let bodyStart = skipBalanced(tokens, open);
      while (bodyStart < tokens.length && !isPunct(tokens[bodyStart], '{') && !isPunct(tokens[bodyStart], '='))
        bodyStart++;
      if (!isPunct(tokens[bodyStart], '{')) continue;
      const end = skipBalanced(tokens, bodyStart);
      const passed = new Set();
      for (let k = bodyStart + 1; k < end; k++) {
        if (tokens[k].type !== 'ident') continue;
        const spec = callSpecFor(tokens, k, null);
        if (!spec) continue;
        for (const arg of selectedArguments(tokens, k + 1, spec)) {
          if (arg.length === 1 && isIdent(arg[0])) passed.add(arg[0].value);
        }
      }
      const indices = [];
      const names = [];
      params.forEach((param, idx) => {
        if (param.name && param.string && passed.has(param.name)) {
          indices.push(idx);
          names.push(param.name);
        }
      });
      if (!indices.length) continue;
      const shape = indices.join(',') + '|' + names.join(',');
      const known = found.get(name);
      if (known && known.shape !== shape) conflicting.add(name);
      else found.set(name, { indices, names, shape });
    }
  }
  const out = new Map();
  for (const [name, spec] of found)
    if (!conflicting.has(name)) out.set(name, { indices: spec.indices, names: spec.names });
  return out;
}

const DECLARATION_START = new Set([
  'val',
  'var',
  'fun',
  'const',
  'private',
  'internal',
  'public',
  'class',
  'object',
  'enum',
  'data',
  'sealed',
  'companion',
]);

/** Tokens of the initialiser that starts after `tokens[eq]`: up to the next top-level declaration. */
function initializerTokens(tokens, eq) {
  const out = [];
  let depth = 0;
  for (let k = eq + 1; k < tokens.length; k++) {
    const t = tokens[k];
    if (isPunct(t, '(') || isPunct(t, '[') || isPunct(t, '{')) depth++;
    else if (isPunct(t, ')') || isPunct(t, ']') || isPunct(t, '}')) {
      if (depth === 0) break;
      depth--;
    } else if (depth === 0 && t.type === 'ident' && DECLARATION_START.has(t.value)) break;
    out.push(t);
  }
  return out;
}

// `tr(PLATFORM_CHANGED)` in one file, `const val PLATFORM_CHANGED = "..."` in another.
const CONSTANT_NAME_RE = /^[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+$/;

/**
 * Property names (and UPPER_SNAKE constants) whose value reaches `tr(x.name)` somewhere in the sources (`tr(card.title)`, `tr(need.note)`), so
 * literals given to those properties of enum entries are collected (`Walk1("Walk to tram platform B", ...)`).
 */
export function deriveTranslatedFields(sources, wrappers) {
  const fields = new Set();
  for (const source of sources) {
    const tokens = tokenizeKotlin(source);
    for (let i = 0; i < tokens.length; i++) {
      if (tokens[i].type !== 'ident') continue;
      const spec = callSpecFor(tokens, i, wrappers);
      if (!spec) continue;
      for (const arg of selectedArguments(tokens, i + 1, spec)) {
        const name = referenceName(arg);
        if (name && (arg.length >= 2 || CONSTANT_NAME_RE.test(name))) fields.add(name);
      }
    }
    // `val WORDS = listOf(...) + Kind.entries.mapNotNull { it.word }`: the words are passed through `tr(it)` one by one.
    for (let i = 0; i + 1 < tokens.length; i++) {
      if (!isIdent(tokens[i], 'val') || !isIdent(tokens[i + 1]) || !STATIC_UI_VALS.has(tokens[i + 1].value)) continue;
      let eq = i + 2;
      while (eq < tokens.length && !isPunct(tokens[eq], '=')) eq++;
      const init = initializerTokens(tokens, eq);
      init.forEach((t, k) => {
        if (isIdent(t, 'it') && isIdent(init[k + 1]) && !isPunct(init[k + 2], '(')) fields.add(init[k + 1].value);
      });
    }
  }
  return fields;
}

// Compose animation APIs whose `label = "..."` names the animation for tooling and is never shown.
const DEBUG_LABEL_CALL_RE =
  /^(?:animate\w*|AnimatedContent|AnimatedVisibility|Crossfade|updateTransition|rememberInfiniteTransition)$/;

/** Name of the call whose argument list contains `tokens[index]`, or null. */
function enclosingCall(tokens, index) {
  let depth = 0;
  for (let k = index - 1; k >= 0; k--) {
    const t = tokens[k];
    if (isPunct(t, ')') || isPunct(t, ']') || isPunct(t, '}')) depth++;
    else if (isPunct(t, '[') || isPunct(t, '{')) {
      if (depth === 0) return null;
      depth--;
    } else if (isPunct(t, '(')) {
      if (depth === 0) return isIdent(tokens[k - 1]) ? tokens[k - 1].value : null;
      depth--;
    }
  }
  return null;
}

/**
 * Same-file sources of a name passed to `tr(name)` / `tr(x.name)`: `val name = <expr>`, `val name get() = <expr>`,
 * named arguments `name = <expr>` (`NoticeState(message = "...")`, `copy(error = "...")`) and
 * `for ((a, name) in listOf("x" to "Label"))`. Only [expressionStrings] values count.
 */
function addReferencedValues(tokens, names, out) {
  if (!names.size) return;
  for (let i = 0; i < tokens.length; i++) {
    const tok = tokens[i];
    if (tok.type !== 'ident') continue;
    if ((tok.value === 'val' || tok.value === 'var') && isIdent(tokens[i + 1]) && names.has(tokens[i + 1].value)) {
      let j = i + 2;
      if (isIdent(tokens[j], 'get') && isPunct(tokens[j + 1], '(') && isPunct(tokens[j + 2], ')')) j += 3;
      else if (isPunct(tokens[j], ':')) {
        j++;
        while (isIdent(tokens[j])) j++;
      }
      if (isPunct(tokens[j], '=')) expressionStrings(tokens, j + 1, out);
      continue;
    }
    if (
      names.has(tok.value) &&
      isPunct(tokens[i + 1], '=') &&
      (isPunct(tokens[i - 1], '(') || isPunct(tokens[i - 1], ',')) &&
      !DEBUG_LABEL_CALL_RE.test(enclosingCall(tokens, i) || '')
    ) {
      expressionStrings(tokens, i + 2, out);
      continue;
    }
    if (
      tok.value === 'for' &&
      isPunct(tokens[i + 1], '(') &&
      isPunct(tokens[i + 2], '(') &&
      isIdent(tokens[i + 3]) &&
      isPunct(tokens[i + 4], ',') &&
      isIdent(tokens[i + 5]) &&
      isPunct(tokens[i + 6], ')') &&
      isIdent(tokens[i + 7], 'in') &&
      isIdent(tokens[i + 8]) &&
      /^(?:listOf|mapOf|linkedMapOf)$/.test(tokens[i + 8].value) &&
      isPunct(tokens[i + 9], '(')
    ) {
      const side = names.has(tokens[i + 5].value) ? 1 : names.has(tokens[i + 3].value) ? 0 : -1;
      if (side < 0) continue;
      for (const pair of parseCallArguments(tokens, i + 9).args) {
        const to = pair.findIndex((t) => isIdent(t, 'to'));
        if (to > 0) expressionStrings(side === 0 ? pair.slice(0, to) : pair.slice(to + 1), 0, out);
      }
    }
  }
}

/** Enum entries `Name("Label", "Detail")` of `enum class X(val title: String, val detail: String)` for translated fields. */
function addEnumFields(tokens, fields, out) {
  if (!fields.size) return;
  for (let i = 0; i + 3 < tokens.length; i++) {
    if (
      !isIdent(tokens[i], 'enum') ||
      !isIdent(tokens[i + 1], 'class') ||
      !isIdent(tokens[i + 2]) ||
      !isPunct(tokens[i + 3], '(')
    )
      continue;
    const params = parseCallArguments(tokens, i + 3).args;
    const wanted = [];
    params.forEach((param, idx) => {
      const p = param.filter((t) => !isIdent(t, 'val') && !isIdent(t, 'private') && !isIdent(t, 'internal'));
      if (isIdent(p[0]) && isPunct(p[1], ':') && isIdent(p[2], 'String') && fields.has(p[0].value)) wanted.push(idx);
    });
    let brace = skipBalanced(tokens, i + 3);
    while (brace < tokens.length && !isPunct(tokens[brace], '{')) brace++;
    if (!wanted.length || brace >= tokens.length) continue;
    const end = skipBalanced(tokens, brace);
    for (let j = brace + 1; j < end; j++) {
      // Entries sit at depth 1 as `Name(args)`, before the first `;` (dropped by the tokenizer) or member declaration.
      if (isIdent(tokens[j], 'fun') || isIdent(tokens[j], 'val') || isIdent(tokens[j], 'companion')) break;
      if (
        isIdent(tokens[j]) &&
        isPunct(tokens[j + 1], '(') &&
        (isPunct(tokens[j - 1], '{') || isPunct(tokens[j - 1], ','))
      ) {
        const args = parseCallArguments(tokens, j + 1).args;
        for (const idx of wanted) if (args[idx]) expressionStrings(args[idx], 0, out);
        j = skipBalanced(tokens, j + 1) - 1;
      }
    }
  }
}

/** Shared context for extraction across files: derived wrapper call specs and translated property names. */
export function translationContext(sources) {
  const wrappers = deriveWrapperSpecs(sources);
  return { wrappers, fields: deriveTranslatedFields(sources, wrappers) };
}

/** Extract static English UI strings per Kotlin source, with wrappers and fields derived across all of them. */
export function extractKotlinLiteralsFromSources(sources) {
  const context = translationContext(sources);
  return sources.map((source) => extractKotlinTranslationLiterals(source, context));
}

/** Extract static English UI strings from one Kotlin source file's text. */
export function extractKotlinTranslationLiterals(source, context = null) {
  const out = new Set();
  const tokens = tokenizeKotlin(source);
  const wrappers = context?.wrappers || null;
  const referenced = new Set();

  for (let i = 0; i < tokens.length; i++) {
    const tok = tokens[i];
    if (tok.type !== 'ident') continue;

    // 1. Direct calls: tr(...), phrase(...), Section(...), Toggle(...), ActionIcon(...), tell(...), etc.
    // Only the value an argument evaluates to counts: not `if` conditions, `when` match arms or nested call arguments.
    const spec = callSpecFor(tokens, i, wrappers);
    if (spec) {
      for (const argTokens of selectedArguments(tokens, i + 1, spec)) {
        expressionStrings(argTokens, 0, out);
        const name = referenceName(argTokens);
        if (name) referenced.add(name);
      }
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
              if (
                tokens[k].type === 'ident' &&
                (tokens[k].value === 'fun' || tokens[k].value === 'val' || tokens[k].value === 'class')
              )
                break;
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
          args.forEach((a) => addPlainStrings(a, out));
        }
        // `val WORDS = listOf(CANCELLED, PLATFORM)` with `const val CANCELLED = "..."` in the same file.
        for (const t of initializerTokens(tokens, eq)) {
          if (t.type === 'ident' && /^[A-Z][A-Z0-9_]+$/.test(t.value) && t.value !== name) referenced.add(t.value);
        }
      } else if (STATIC_MAP_VALUE_VALS.has(name)) {
        let eq = i + 2;
        while (eq < tokens.length && !(tokens[eq].type === 'punct' && tokens[eq].value === '=')) eq++;
        if (tokens[eq + 1]?.type === 'ident' && tokens[eq + 2]?.value === '(') {
          const { args } = parseCallArguments(tokens, eq + 2);
          for (const pairTokens of args) {
            const toIdx = pairTokens.findIndex((t) => t.type === 'ident' && t.value === 'to');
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

  for (const name of context?.fields || []) if (CONSTANT_NAME_RE.test(name)) referenced.add(name);
  addReferencedValues(tokens, referenced, out);
  addEnumFields(tokens, context?.fields || new Set(), out);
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
  return webValue(root, 'apps/web/src/places.ts', 'CATEGORIES')
    .map((c) => c.label)
    .filter(isAllowlistedUiKey)
    .map((s) => s.trim());
}

/**
 * Collect the deduplicated, sorted static translation key allowlist from `root` without writing files.
 * @param {string} root absolute path of the repository root
 */
export function collectTranslationKeys(root) {
  if (!path.isAbsolute(root)) throw new Error('translation-keys: root must be an absolute path');

  const dictKeys = new Set();
  const i18nDir = path.join(root, 'shared', 'i18n');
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
  const kotlinRoot = path.join(root, 'apps/android', 'app', 'src', 'main', 'kotlin');
  const ktFiles = listKotlinFiles(kotlinRoot);
  if (ktFiles.length === 0) throw new Error(`translation-keys: no Kotlin files found under ${kotlinRoot}`);
  for (const literals of extractKotlinLiteralsFromSources(ktFiles.map((file) => fs.readFileSync(file, 'utf8')))) {
    for (const literal of literals) kotlinKeys.add(literal);
  }
  for (const extra of EXTRA_STATIC_TEMPLATES) {
    if (isAllowlistedUiKey(extra)) kotlinKeys.add(extra);
  }

  const all = new Set([...dictKeys, ...kotlinKeys]);
  const keys = Array.from(all).sort();
  if (keys.length < 200) {
    throw new Error(
      `translation-keys: only ${keys.length} keys extracted; expected full UI dictionary and Kotlin sources`,
    );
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

/** Fixtures for the extraction rules: `node apps/android/tools/translation-keys.mjs --self-test` exits 1 on a failure. */
export function selfTest() {
  const cases = [
    [
      'if branches, not the condition',
      'Text(tr(if (mode == "walk") "Walk there" else "Ride there"))',
      ['Ride there', 'Walk there'],
    ],
    [
      'when arms, not match strings',
      'tr(when (k) { "bus", "tram" -> "Bus stop"; else -> "Other stop" })',
      ['Bus stop', 'Other stop'],
    ],
    ['nested call arguments are data', 'Notice(it.str("text") ?: "")', []],
    ['comparison is not assignment', 'val shown = tr(label); if (label != "hidden label") x()', []],
    ['concatenated literals join', 'tr("Part one, " + "part two")', ['Part one, part two']],
    ['text + variable is dynamic', 'tr("Hello there " + name)', []],
    [
      'local val through tr(name)',
      'val warning = when { a -> "Live vehicles are unavailable"; else -> null }\nText(tr(warning))',
      ['Live vehicles are unavailable'],
    ],
    [
      'getter through translate(x.heading)',
      'val heading get() = if (walk) "Time to leave" else "Your ride leaves soon"\nAppLocalization.translate(item.heading)',
      ['Time to leave', 'Your ride leaves soon'],
    ],
    [
      'named argument through tr(x.message)',
      'notice = NoticeState(message = "Could not load it.", isError = true)\ntr(notice.message)',
      ['Could not load it.'],
    ],
    ['animation debug labels are skipped', 'AnimatedContent(page, label = "intro page") {}\ntr(speed.label)', []],
    [
      'for destructuring of pairs',
      'for ((id, name) in listOf("light" to "Light", "dark" to "Dark")) Text(tr(name))',
      ['Dark', 'Light'],
    ],
    ['list element by index', 'tr(listOf("Relaxed", "Steady")[i])', ['Relaxed', 'Steady']],
    ['AppLocalization.format only', 'AppLocalization.format("Walk to {1}", x); "%d items".format(n)', ['Walk to {1}']],
    [
      'WORDS list resolves same-file constants',
      'const val CANCELLED = "{1} is cancelled."\nconst val LATE = "{1} is late."\nconst val NOT_LISTED = "{1} is never said."\nval WORDS: List<String> = listOf(CANCELLED, LATE)',
      ['{1} is cancelled.', '{1} is late.'],
    ],
    [
      "when result before the next arm's strings",
      'fun liftKind(kind: String) = when (kind) {\n"chair_lift" -> "Chair lift"\n"gondola", "mixed_lift" -> "Gondola"\nelse -> "Lift"\n}\nText(tr(liftKind(k)))',
      ['Chair lift', 'Gondola', 'Lift'],
    ],
    ['identifiers stay out', 'tr(if (a) "Open" else "HH:mm"); tr("ic_stat_bell")', ['Open']],
  ];
  const failures = [];
  for (const [name, source, want] of cases) {
    const got = extractKotlinLiteralsFromSources([source])[0];
    if (JSON.stringify(got) !== JSON.stringify([...want].sort())) failures.push(name + ': got ' + JSON.stringify(got));
  }
  // Wrappers and enum fields are derived across files.
  const [wrapperDecl, wrapperUse, enumDecl, enumUse] = extractKotlinLiteralsFromSources([
    'private fun DockItem(icon: ImageVector, title: String, modifier: Modifier = Modifier) { Text(tr(title)) }',
    'DockItem(Icons.Rounded.Navigation, "Resume", Modifier.weight(1f)); DockItem(icon, title = "Departures")',
    'internal enum class DemoCard(val title: String, val id: String) { Walk1("Walk to platform B", "walk-1"), Done("You have arrived", "done") }',
    'Text(tr(card.title))',
  ]);
  if (wrapperDecl.length) failures.push('wrapper declaration: ' + JSON.stringify(wrapperDecl));
  if (JSON.stringify(wrapperUse) !== JSON.stringify(['Departures', 'Resume']))
    failures.push('wrapper call: ' + JSON.stringify(wrapperUse));
  if (JSON.stringify(enumDecl) !== JSON.stringify(['Walk to platform B', 'You have arrived']))
    failures.push('enum fields: ' + JSON.stringify(enumDecl));
  if (enumUse.length) failures.push('enum use: ' + JSON.stringify(enumUse));
  // `RideKind.entries.mapNotNull { it.word }` in one file, `enum class RideKind(val word: String?)` in another.
  const [wordsDecl, wordsEnum] = extractKotlinLiteralsFromSources([
    'object Text { val WORDS: List<String> = listOf("Said once") + Kind.entries.mapNotNull { it.word } }',
    'enum class Kind(val word: String?) { TRAIN(null), TRAM("Tram"), CABLE("Cable car") }',
  ]);
  if (JSON.stringify(wordsDecl) !== JSON.stringify(['Said once']))
    failures.push('WORDS declaration: ' + JSON.stringify(wordsDecl));
  if (JSON.stringify(wordsEnum) !== JSON.stringify(['Cable car', 'Tram']))
    failures.push('WORDS enum words: ' + JSON.stringify(wordsEnum));
  // The allowlist gate itself.
  for (const bad of [
    'https://example.com',
    '#ff0000',
    'ch:1:sloid:7000',
    'IC 8',
    '620 m',
    'snake_case_id',
    'Hello $name',
  ]) {
    if (isAllowlistedUiKey(bad)) failures.push('allowlisted: ' + bad);
  }
  return failures;
}

// node translation-keys.mjs <root> <assets>   |   node translation-keys.mjs --self-test
if (
  import.meta.url === new URL(process.argv[1] || '', 'file:///').href ||
  process.argv[1]?.endsWith('translation-keys.mjs')
) {
  if (process.argv[2] === '--self-test') {
    const failures = selfTest();
    console.log(
      failures.length
        ? 'translation-keys self-test failed:\n  ' + failures.join('\n  ')
        : 'translation-keys self-test passed',
    );
    if (failures.length) process.exit(1);
  }
  if (process.argv.length === 4) {
    console.log(bundleTranslationKeys(path.resolve(process.argv[2]), path.resolve(process.argv[3])));
  }
}
