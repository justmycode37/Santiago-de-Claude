// Draws models of data/vehicles3d/ and data/landmarks3d/ in a browser: node tools/models-look/look.mts jobs.json out/ [--home folder] [--browser chromium|webkit] [--exe the browser's program]
// jobs.json: { "name": { "size": [1200, 700], "kind": "vehicle", "id": "bernmobil-tramlink", "eye": [x, y, z], "at": [x, y, z], "degrees": 36, "dark": false, "level": 0 } }
// Playwright is not among the project's packages: PW=<folder with node_modules/playwright-core>.
import fs from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';
import path from 'node:path';
import { parseArgs } from 'node:util';
import { build } from 'esbuild';
import type { Job } from './page.mts';

const HERE = import.meta.dirname,
  {
    values,
    positionals: [list, out],
  } = parseArgs({
    allowPositionals: true,
    options: {
      home: { type: 'string', default: path.join(HERE, '../../data') },
      browser: { type: 'string', default: 'chromium' },
      exe: { type: 'string' },
    },
  });
if (!list || !out) throw new Error('node tools/models-look/look.mts jobs.json out/');
const jobs = JSON.parse(fs.readFileSync(list, 'utf8')) as Record<string, Job & { size: [number, number] }>;
const made = await build({
  entryPoints: [path.join(HERE, 'page.mts'), path.join(HERE, 'worker.mts')],
  bundle: true,
  format: 'esm',
  write: false,
  outdir: '/',
});
const code = new Map(made.outputFiles.map((f) => [`/${path.basename(f.path)}`, f.contents])),
  home = path.resolve(values.home);
const server = http.createServer((q, r) => {
  const name = new URL(q.url ?? '/', 'http://x').pathname,
    js = code.get(name),
    file = path.join(home, name);
  const body =
    name === '/'
      ? '<!doctype html><body style="margin:0"><canvas style="display:block"></canvas><script type="module" src="page.js"></script>'
      : (js ??
        (/^\/(vehicles|landmarks)3d\/[\w.-]+$/.test(name) && fs.existsSync(file) ? fs.readFileSync(file) : null));
  r.writeHead(body === null ? 404 : 200, {
    'content-type':
      name === '/'
        ? 'text/html'
        : js
          ? 'text/javascript'
          : name.endsWith('.webp')
            ? 'image/webp'
            : 'application/octet-stream',
  }).end(body ?? '');
});
await new Promise<void>((done) => server.listen(0, '127.0.0.1', done));
const { port } = server.address() as { port: number };
type Page = {
  goto(url: string): Promise<unknown>;
  on(e: 'pageerror', f: (e: Error) => void): void;
  evaluate<T, A>(f: (a: A) => T, a: A): Promise<Awaited<T>>;
  locator(s: string): { screenshot(o: { path: string }): Promise<unknown> };
  close(): Promise<void>;
};
const kinds = createRequire(path.resolve(process.env.PW ?? `${process.env.HOME}/perf-bench`, 'x'))(
  'playwright-core',
) as Record<string, { launch(o: object): Promise<{ newPage(o: object): Promise<Page>; close(): Promise<void> }> }>;
const browser = await kinds[values.browser].launch({
  executablePath: values.exe,
  args: values.browser === 'chromium' ? ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'] : [],
});
try {
  fs.mkdirSync(out, { recursive: true });
  for (const [
    name,
    {
      size: [width, height],
      ...job
    },
  ] of Object.entries(jobs)) {
    const page = await browser.newPage({ viewport: { width, height } });
    page.on('pageerror', (e) => console.error(name, e.message));
    await page.goto(`http://127.0.0.1:${port}/`);
    const ms = await page.evaluate(
      ({ job, width, height }) => {
        Object.assign(document.querySelector('canvas')!, { width, height });
        return (window as unknown as { draw(j: typeof job): Promise<number> }).draw(job);
      },
      { job, width, height },
    );
    await page.locator('canvas').screenshot({ path: path.join(out, `${name}.png`) });
    console.log(`${name}: shapes unpacked in ${ms.toFixed(1)} ms`);
    await page.close();
  }
} finally {
  await browser.close();
  server.close();
}
