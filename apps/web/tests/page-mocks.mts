// Stub the named imports of a page so Node runs its real exports without starting the app.
import fs from 'node:fs';
import path from 'node:path';
import { SRC_URL, WEB, anyProxy, type MockSpec } from './test-util.mts';

export function standIns(files: string[], real: string[], own: Record<string, Record<string, unknown>>): MockSpec[] {
  const names = new Map<string, Record<string, unknown>>();
  for (const file of files) {
    const source = fs.readFileSync(path.join(WEB, file), 'utf8');
    for (const [, list, from] of source.matchAll(/^import\s*\{([^}]*)\}\s*from\s*['"]([.][^'"]+)['"]/gm)) {
      const at = path.posix.join(path.posix.dirname(file), from).replace(/^src\//, '');
      if (real.includes(at) || /\/(marks|overlay)\.ts$/.test(at)) continue; // (those come with map.ts)
      const exports = names.get(at) ?? names.set(at, {}).get(at)!;
      for (const name of list.split(',').map((s) => s.trim()))
        if (name && !name.startsWith('type ')) exports[name.split(/\s+as\s+/)[0]] = anyProxy();
    }
  }
  return [...names].map(([at, m]) => [at, at === 'app/map.ts' ? { ...own[at] } : { ...m, ...own[at] }, SRC_URL]);
}
