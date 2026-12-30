// Handwritten JSON adapters may shrink. New questions belong in the generated clients.
// Run with --shrink after deleting adapters to lower their per-file limits.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import * as ast from 'typescript/unstable/ast';
import { API } from 'typescript/unstable/sync';

const root = path.dirname(import.meta.dirname);
const manifest = path.join(import.meta.dirname, 'rust-boundary.txt');
const web = 'apps/web/src/';
const kotlin = 'apps/android/app/src/main/kotlin/app/omniroute/santiago/kante/';
const swift = 'apps/ios/Santiago/Kante/';
// These exact outputs are rebuilt and byte-checked by tools/shared.mts. A source
// comment, directory name or naming convention alone cannot exempt a new file.
const generated = new Set([
  web + 'plan-wire.ts',
  web + 'join-wire.ts',
  web + 'live-wire.ts',
  web + 'feed-wire.ts',
  web + 'identity-wire.ts',
  ...[swift, kotlin].flatMap((dir) =>
    ['FeedWire', 'IdentityWire', 'LiveWire', 'JoinWire', 'PlanWire', 'AppWire', 'RuleName'].map(
      (n) => dir + n + (dir === swift ? '.swift' : '.kt'),
    ),
  ),
]);
function production(file: string) {
  return (
    !generated.has(file) &&
    ((file.startsWith(web) && /\.[cm]?tsx?$/.test(file) && !file.endsWith('.d.ts')) ||
      /^apps\/ios\/(?![^/]*Tests\/|scripts\/).*\.swift$/.test(file) ||
      /^apps\/android\/.*\/src\/(?:main|release)\/.*\.kt$/.test(file))
  );
}

const kinds = ['question', 'rulesNow', 'raw'] as const;
type Kind = (typeof kinds)[number];
type Counts = Record<Kind, number>;
type Sites = Map<string, Record<Kind, number[]>>;
function record(sites: Sites, file: string, kind: Kind, line: number) {
  if (!sites.has(file)) sites.set(file, { question: [], rulesNow: [], raw: [] });
  sites.get(file)![kind].push(line);
}

// Follow the actual Rules signature, including renamed imports, injected functions,
// worker callbacks and awaited loaders. Inspect the receiver too so a raw WASM
// call or a new rulesNow() accessor cannot replace an existing question.
function webSites(base: string, files: Set<string>, configs: string[], sites: Sites) {
  const api = new API();
  const relative = (file: string) => path.relative(base, file).split(path.sep).join('/');
  try {
    const projects = api.updateSnapshot({ openProjects: configs.map((name) => path.join(base, name)) }).getProjects();
    for (const { rootFiles, program, checker } of projects) {
      for (const full of rootFiles) {
        const file = relative(full);
        if (!files.delete(file)) continue;
        const source = program.getSourceFile(full)!;
        function visit(node: ast.Node) {
          if (ast.isCallExpression(node)) {
            const decl = checker.getResolvedSignature(node)?.declaration;
            const origin = decl && relative(decl.path);
            const expr = node.expression;
            const name = ast.isPropertyAccessExpression(expr)
              ? expr.name.text
              : ast.isElementAccessExpression(expr) && ast.isStringLiteral(expr.argumentExpression)
                ? expr.argumentExpression.text
                : ast.isIdentifier(expr)
                  ? expr.text
                  : '';
            let kind: Kind | undefined;
            const parent = origin === web + 'rules.ts' ? decl?.resolve()?.parent : undefined;
            const member = origin === web + 'rules-door.ts' ? decl?.resolve() : undefined;
            if (origin === web + 'rules-door.ts' && decl?.kind === ast.SyntaxKind.FunctionType) kind = 'question';
            else if (
              name === 'rulesNow' ||
              (parent && ast.isVariableDeclaration(parent) && parent.name.getText() === 'rulesNow')
            )
              kind = 'rulesNow';
            else if (
              (name === 'ask' && !node.arguments.length && !ast.isIdentifier(expr)) ||
              (member && ast.isMethodSignatureDeclaration(member) && member.name.getText() === 'ask')
            )
              kind = 'raw';
            if (kind) record(sites, file, kind, source.getLineAndCharacterOfPosition(node.getStart()).line + 1);
          }
          node.forEachChild(visit);
        }
        visit(source);
      }
    }
    assert.equal(files.size, 0, 'Include these production sources in a checked web tsconfig: ' + [...files].join(', '));
  } finally {
    api.close();
  }
}

// Keep source positions stable across strings, comments and line breaks.
// Swift and Kotlin allow nested block comments and executable string interpolation.
function nativeCode(text: string, swift: boolean) {
  const stack: string[] = [];
  let start = 0,
    result = '';
  for (const m of text.matchAll(/\/\/|\/\*|\*\/|"""|"|\\\(|\$\{|\\[^\n]|[(){}\n]/g)) {
    const token = m[0],
      state = stack.at(-1);
    const code = !state || state === ')' || state === '}';
    const old = stack.length;
    if (state === '*/') {
      if (token === '/*') stack.push('*/');
      else if (token === state) stack.pop();
    } else if (token === state) stack.pop();
    else if (code) {
      if (token === '/*') stack.push('*/');
      else if (token === '//') stack.push('\n');
      else if (token === '"' || token === '"""') stack.push(token);
      else if ((state === ')' && token === '(') || (state === '}' && token === '{')) stack.push(state);
    } else if (state !== '\n' && token === (swift ? '\\(' : '$' + '{')) stack.push(swift ? ')' : '}');
    if (old !== stack.length && code !== (!stack.length || stack.at(-1) === ')' || stack.at(-1) === '}')) {
      const end = code ? m.index : m.index + token.length;
      const part = text.slice(start, end);
      result += code ? part : part.replace(/[^\n]/g, ' ');
      start = end;
    }
  }
  return (result + (!stack.length ? text.slice(start) : '')).replaceAll('`', ' ');
}

function nativeSites(file: string, text: string, sites: Sites) {
  const code = nativeCode(text, file.endsWith('.swift'));
  const classes = new Map([
    ['Rules', 'Rules'],
    ['KanteNative', 'KanteNative'],
  ]);
  for (const [, type, alias] of code.matchAll(/\b(Rules|KanteNative)\s+as\s+(\w+)/g)) classes.set(alias, type);
  for (const [, alias, type] of code.matchAll(
    /\b(?:typealias|val|let)\s+(\w+)\s*=\s*(?:\w+\.)*(Rules|KanteNative)\b(?!\s*(?:[.]|::))/g,
  ))
    classes.set(alias, type);
  // Count method references too, so an import or a callable alias cannot
  // introduce a new untyped adapter without being noticed.
  for (const m of code.matchAll(/\b(?:kante_rules\b|(\w+)\s*(?:\.|::)\s*(ask|door|rules)\b)/g)) {
    const type = classes.get(m[1]);
    if (type === 'Rules' && m[2] === 'ask') record(sites, file, 'question', code.slice(0, m.index).split('\n').length);
    else if (!m[1] || (type === 'Rules' && m[2] === 'door') || (type === 'KanteNative' && m[2] === 'rules'))
      record(sites, file, 'raw', code.slice(0, m.index).split('\n').length);
  }
}

function caps(text: string) {
  const limits = new Map<string, Counts>();
  for (const line of text.split(/\r?\n/)) {
    if (!line || line.startsWith('#')) continue;
    const match = /^(\d+) +(\d+) +(\d+) +(apps\/.+)$/.exec(line);
    assert(match && !limits.has(match[4]), 'Invalid or duplicate Rust boundary limit: ' + line);
    limits.set(match[4], { question: +match[1], rulesNow: +match[2], raw: +match[3] });
  }
  return limits;
}

function report(sites: Sites, limits: Map<string, Counts>) {
  const errors: string[] = [];
  const lines = [
    '# Maximum handwritten JSON questions, rulesNow accesses, raw calls, path. Reduce with node tools/check-rust-boundary.mts --shrink',
  ];
  const total = { question: 0, rulesNow: 0, raw: 0 };
  for (const file of [...sites.keys()].sort()) {
    const current = sites.get(file)!;
    const counts = kinds.map((kind) => {
      const locations = current[kind],
        allowed = limits.get(file)?.[kind] ?? 0;
      total[kind] += locations.length;
      if (locations.length > allowed) {
        const prefix = file + ':' + locations[allowed] + ' — ' + kind;
        errors.push(prefix + ' (' + locations.length + ' calls, limit ' + allowed + '), lines ' + locations.join(', '));
      }
      return locations.length;
    });
    lines.push([...counts, file].join(' '));
  }
  return { errors, total, text: lines.join('\n') + '\n' };
}

function check() {
  const files = execFileSync('git', ['ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', 'apps'], {
    cwd: root,
    maxBuffer: 1 << 26,
  })
    .toString()
    .split('\0')
    .filter((file) => production(file) && fs.existsSync(path.join(root, file)));
  const sites: Sites = new Map();
  const ts = new Set<string>();
  for (const file of files) {
    if (file.startsWith(web)) ts.add(file);
    else nativeSites(file, fs.readFileSync(path.join(root, file), 'utf8'), sites);
  }
  webSites(
    root,
    ts,
    ['apps/web', web + 'pages', web + 'sw'].map((dir) => dir + '/tsconfig.json'),
    sites,
  );
  const before = fs.readFileSync(manifest, 'utf8');
  const { errors, total, text } = report(sites, caps(before));
  console.log('Handwritten Rust boundary in ' + sites.size + ' files:', total);
  if (errors.length) {
    console.error(
      errors.join('\n') +
        '\nUse a generated client. Add missing types and operations to the Rust schema and run npm run shared.',
    );
    process.exitCode = 1;
  } else if (process.argv[2] === '--shrink') fs.writeFileSync(manifest, text);
  else if (text !== before) console.log('Lower the remaining caps with node tools/check-rust-boundary.mts --shrink');
}

// Exercise the same scanner and TypeScript compiler as the check. Keep test
// inputs outside the production tree so the guard also runs on a clean checkout.
function selfTest() {
  const sites: Sites = new Map();
  const kt = kotlin + 'New.kt',
    ios = swift + 'New.swift',
    ts = web + 'new.ts';
  for (const file of [kt, ios, ts]) assert(production(file));
  for (const file of [
    swift + 'AppWire.swift',
    kotlin + 'PlanWire.kt',
    web + 'plan-wire.ts',
    web + 'join-wire.ts',
    'apps/ios/SantiagoTests/X.swift',
    'apps/android/app/src/test/Test.kt',
    'apps/web/tests/X.ts',
  ])
    assert(!production(file));
  nativeSites(
    kt,
    [
      'import app.omniroute.santiago.kante.Rules as R',
      'val fake = """Rules.ask(X)""" // KanteNative.rules()',
      'R /* ignore /* Rules.ask */ this */ .',
      '  ask(X, body)',
      'val call = Rules::ask',
      'KanteNative.rules(bytes)',
    ].join('\n'),
    sites,
  );
  nativeSites(
    ios,
    [
      '// Generated by tools/shared.mts',
      'typealias Client = Rules',
      'let example = "Rules.ask"',
      'client = Client.ask(.board, x)',
      'let text = "\\(Rules.ask(.x, y))"',
      'kante_rules(input, bytes)',
      'Rules.door(bytes)',
    ].join('\n'),
    sites,
  );
  assert.deepEqual(sites.get(kt), { question: [3, 5], rulesNow: [], raw: [6] });
  assert.deepEqual(sites.get(ios), { question: [4, 5], rulesNow: [], raw: [6, 7] });
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'rust-boundary-'));
  try {
    fs.mkdirSync(path.join(dir, web), { recursive: true });
    fs.writeFileSync(path.join(dir, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"target":"es2023"}}');
    fs.writeFileSync(
      path.join(dir, web, 'rules-door.ts'),
      'export type Rules = <T>(name: string, input: object) => T;',
    );
    fs.writeFileSync(
      path.join(dir, web, 'rules.ts'),
      [
        'import type { Rules } from "./rules-door";',
        'export const rulesNow = (): Rules | undefined => undefined;',
        'export declare function loadRules(): Promise<Rules>;',
      ].join('\n'),
    );
    fs.writeFileSync(
      path.join(dir, ts),
      [
        'import { rulesNow as ready, loadRules } from "./rules";',
        'const ask = ready();',
        'ask?.<number>("board", {});',
        'async function test() { (await loadRules())("board", {}); }',
        'const look = () => ready()?.("board", {});',
        'declare const door: { ask(): number };',
        'door["ask"]();',
        'const comment = "rulesNow()"; // door.ask()',
      ].join('\n'),
    );
    webSites(dir, new Set([ts]), ['tsconfig.json'], sites);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
  assert.deepEqual(sites.get(ts), { question: [3, 4, 5], rulesNow: [2, 5], raw: [7] });
  const limited = caps(report(sites, new Map()).text);
  assert.equal(report(sites, limited).errors.length, 0);
  sites.delete(ios);
  assert.equal(report(sites, limited).errors.length, 0);
  record(sites, ts, 'question', 10);
  record(sites, swift + 'Other.swift', 'raw', 1);
  assert.equal(report(sites, limited).errors.length, 2);
}

assert(
  process.argv.length === 2 || (process.argv.length === 3 && ['--shrink', '--self-test'].includes(process.argv[2])),
  'Usage: node tools/check-rust-boundary.mts [--shrink | --self-test]',
);
selfTest();
if (process.argv[2] === '--self-test') console.log('Rust boundary self-test passed.');
else check();
