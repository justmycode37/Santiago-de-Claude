// The texts the Swift code hands to the string catalog, found without the compiler (check-strings.mjs). A value filled in is VALUE in them.
import { FORMAT } from './strings.mjs';

export const VALUE = '\u0001';
/** A text of the catalog as `texts` writes it: "%lld of %@" and "\(n) of \(name)" are the same. */
export const shape = (key) => key.replace(FORMAT, (m, at, kind) => (m === '%%' ? '%' : kind ? VALUE : m));

/** Every string of a file, also those within a value filled in, and the code with strings and comments blanked. */
function lex(code) {
  const strings = [],
    blank = code.split('');
  let i = 0;
  const clear = (a, b) => {
    for (let k = a; k < b; k++) if (blank[k] !== '\n') blank[k] = ' ';
  };
  function string() {
    const start = i,
      hashes = /^#*/.exec(code.slice(i, i + 5))[0],
      end = (code.startsWith('"""', i + hashes.length) ? '"""' : '"') + hashes,
      escape = '\\' + hashes;
    let text = '',
      from = i;
    i += end.length;
    while (i < code.length && !code.startsWith(end, i)) {
      if (code.startsWith(escape + '(', i)) {
        i += escape.length + 1;
        clear(from, i);
        run();
        from = i - 1;
        text += VALUE;
      } else if (code.startsWith(escape, i)) {
        i += escape.length;
        const u = /^u\{(\w+)\}/.exec(code.slice(i, i + 12));
        text += u ? String.fromCodePoint(parseInt(u[1], 16)) : ({ n: '\n', t: '\t', '\n': '' }[code[i]] ?? code[i]);
        i += u ? u[0].length : 1;
      } else text += code[i++];
    }
    i += end.length;
    clear(from, i);
    strings.push({ start, end: i, text });
  }
  /** To the bracket that closes, or to the end. */
  function run() {
    for (let depth = 0; i < code.length; ) {
      const from = i;
      if (code.startsWith('//', i)) {
        i = (code.indexOf('\n', i) + 1 || code.length + 1) - 1;
        clear(from, i);
      } else if (code.startsWith('/*', i)) {
        i = code.indexOf('*/', i) + 2;
        clear(from, i);
      } else if (code.startsWith('#/', i)) {
        i = code.indexOf('/#', i + 2) + 2;
        clear(from, i);
      } else if (/^#*"/.test(code.slice(i, i + 5))) string();
      else {
        const c = code[i++];
        if (c === '(') depth++;
        else if (c === ')' && depth-- === 0) return;
      }
    }
  }
  run();
  return { strings, blank: blank.join('') };
}

// (SwiftUI's, whose declarations are not here)
const TAKES = [
  'Text',
  'Button',
  'Label',
  'Toggle',
  'Section',
  'Picker',
  'LabeledContent',
  'LocalizedStringKey',
  'accessibilityLabel',
  'accessibilityHint',
  'accessibilityValue',
  'accessibilityAction',
]
  .map((f) => [f, ''])
  .concat([['String', 'localized']]);
const KEY = 'Localized(?:StringKey|StringResource)';

/** What an argument is known by: its label, else which of those without one it is. `before`: the arguments before it. */
const place = (label, before) =>
  label || before.filter((a) => !/^\s*(?:@\w+ )*(?!_\b)\w+(?: \w+)?:(?!:)/.test(a)).length;

/** What takes a text: functions, and types by their `init` or their properties, each with the argument (`place`). By file; "": in all. */
function takers(files) {
  const all = { '': new Set(TAKES.map(([f, label]) => [f, place(label, [])].join())) };
  for (const { file, blank } of files) {
    const add = (name, label) => {
      for (const where of [file, '']) (all[where] ??= new Set()).add([name, label].join());
    };
    const types = [...blank.matchAll(/\b(?:struct|class|enum|extension) (\w+)/g)];
    const type = (at) => types.findLast((t) => t.index < at)?.[1];
    for (const m of blank.matchAll(/\b(?:func (\w+)(?:<[^>(]*>)?|(init)\??)\(/g))
      arguments_(blank, m.index + m[0].length)
        .split(',')
        .forEach((one, n, all) => {
          const [, label, name] = one.match(new RegExp(`^\\s*(?:@\\w+ )*(\\w+)(?: (\\w+))?: ${KEY}\\b`)) ?? [];
          if (label) add(m[1] ?? type(m.index), place(label === '_' && name ? '' : label, all.slice(0, n)));
        });
    for (const m of blank.matchAll(new RegExp(`\\b(?:let|var) (\\w+): ${KEY}\\b`, 'g'))) add(type(m.index), m[1]);
  }
  return all;
}
/** From `at` to the bracket that closes the call, with what is within brackets blanked. */
function arguments_(blank, at) {
  let out = '';
  for (let depth = 0, i = at; i < blank.length; i++) {
    if (/[)\]}]/.test(blank[i]) && depth-- === 0) break;
    out += depth ? ' ' : blank[i];
    if (/[([{]/.test(blank[i])) depth++;
  }
  return out;
}

const DIRECT = new RegExp(`: ${KEY}\\??\\s*=\\s*$`);
/** Where a text is made: `var title: LocalizedStringKey { … }`, `func name() -> LocalizedStringKey { … }`. */
function makers(blank) {
  return [...blank.matchAll(new RegExp(`(?:->|:) ${KEY}\\??\\s*\\{`, 'g'))].map((m) => {
    const from = m.index + m[0].length;
    return [from, from + arguments_(blank, from).length];
  });
}

/** `sources`: { file, code }. The texts, each with its file and line. */
export function texts(sources) {
  const files = sources.map((s) => ({ ...s, ...lex(s.code) })),
    takes = takers(files),
    found = [];
  for (const { file, code, strings, blank } of files) {
    // (a function of the file's own goes before one of that name elsewhere)
    const made = makers(blank),
      own = new Set([...blank.matchAll(/\bfunc (\w+)/g)].map((m) => m[1]));
    for (const { start, end, text } of strings) {
      const add = () => found.push({ text, file, line: code.slice(0, start).split('\n').length });
      if (
        DIRECT.test(blank.slice(Math.max(0, start - 90), start)) ||
        (made.some(([a, b]) => a <= start && start < b) &&
          /(?:[{:?;\n]|\breturn)\s*$/.test(blank.slice(0, start).replace(/[ \t]+$/, '')) &&
          !/^\s*[:,]/.test(blank.slice(end, end + 9)))
      ) {
        add();
        continue;
      }
      // (the whole argument, or what follows ? and : in it)
      if (
        !/^\s*(?:[,):]|$)/.test(
          blank
            .slice(end, end + 200)
            .trimStart()
            .slice(0, 1),
        )
      )
        continue;
      let i = start - 1,
        depth = 0,
        from = start;
      for (; i >= 0; i--) {
        if (/[)\]}]/.test(blank[i])) depth++;
        else if (/[([{]/.test(blank[i]) && depth-- === 0) break;
        else if (blank[i] === ',' && depth === 0 && from === start) from = i + 1;
      }
      if (blank[i] !== '(') continue;
      if (from === start) from = i + 1;
      const before = blank.slice(from, start),
        label = /^\s*(\w+):(?!:)/.exec(before)?.[1] ?? '',
        rest = before.replace(/^\s*\w+:(?!:)/, '');
      if (rest.trim() && !/[?:]\s*$/.test(rest)) continue;
      const name = /(\w+)$/.exec(blank.slice(Math.max(0, i - 60), i))?.[1];
      if (
        takes[own.has(name) ? file : '']?.has(
          [
            name,
            place(
              label,
              arguments_(blank, i + 1)
                .slice(0, from - i - 1)
                .split(',')
                .slice(0, -1),
            ),
          ].join(),
        )
      )
        add();
    }
  }
  return found;
}
