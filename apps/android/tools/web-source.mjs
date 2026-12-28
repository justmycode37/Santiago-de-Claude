// A constant of the website's TypeScript source, for the Android build. The website's modules start the page as they
// load, so Node cannot import them: only the constant, and what it is made of in the same file, is taken out and run.
import fs from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import path from 'node:path';
import vm from 'node:vm';
import { parse } from 'acorn';

const read = (text) => {
  const code = stripTypeScriptTypes(text),
    constants = new Map();
  for (const statement of parse(code, { ecmaVersion: 'latest', sourceType: 'module' }).body) {
    for (const one of (statement.declaration ?? statement).declarations ?? [])
      if (one.id.type === 'Identifier' && one.init) constants.set(one.id.name, one.init);
  }
  return { code, constants };
};

/**
 * @param {string} root the repository
 * @param {string} file the module, such as apps/web/src/places.ts
 * @param {string} name its constant
 */
export function webValue(root, file, name) {
  const { code, constants } = read(fs.readFileSync(path.join(root, file), 'utf8'));
  if (!constants.has(name)) throw new Error(`${file} has no constant ${name}, which the Android build reads`);
  const taken = [],
    seen = new Set();
  const take = (constant) => {
    if (seen.has(constant)) return;
    seen.add(constant);
    const init = constants.get(constant);
    const visit = (node) => {
      if (!node || typeof node !== 'object') return;
      if (node.type === 'Identifier' && constants.has(node.name)) take(node.name);
      for (const [part, value] of Object.entries(node)) {
        // (the names of properties are not constants)
        const named = !node.computed && (part === 'key' || (part === 'property' && node.type === 'MemberExpression'));
        if (!named && typeof value === 'object') [value].flat().forEach(visit);
      }
    };
    visit(init);
    taken.push(`const ${constant} = ${code.slice(init.start, init.end)};`);
  };
  take(name);
  return vm.runInNewContext(`${taken.join('\n')}\n${name}`, {}, { filename: file, timeout: 10_000 });
}
