import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';

const [model, binary, mode] = process.argv.slice(2);
const api = createRequire(import.meta.url)(model);
const result = { current: [], rust: [] };
const rounds = mode === 'warm' ? 110 : 1;
for (let i = 0; i < rounds; i++) {
  for (const name of mode === 'warm' ? (i % 2 ? ['current', 'rust'] : ['rust', 'current']) : [mode]) {
    const initial = process.memoryUsage().rss;
    const start = performance.now();
    const group = api[name](api.palette, () => readFileSync(binary));
    const ms = performance.now() - start;
    if (mode !== 'warm' || i >= 10)
      result[name].push({
        ms,
        peakKiB: process.resourceUsage().maxRSS,
        deltaKiB: process.memoryUsage().rss / 1024 - initial / 1024,
        wasmBytes: api.memory() ?? 0,
      });
    for (const child of group.children) {
      child.geometry.dispose();
      child.material.dispose();
    }
  }
}
console.log(JSON.stringify(result));
