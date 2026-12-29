import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { describe, it } from 'node:test';
import { buildWeb, REPO_ROOT } from '../scripts/build.mts';

describe('release build output verification', () => {
  it('builds a self-contained release bundle with zero external CDN script tags', async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'santiago-web-build-'));
    try {
      const result = await buildWeb({ release: true, noConfig: true, outDir: tmpDir });
      assert.ok(result.files.length >= 14);

      const required = [
        'index.html',
        'main.js',
        'sw.js',
        'version.js',
        'manifest.webmanifest',
        'styles/app.css',
        'styles/maplibre-gl.css',
        'maplibre-gl-worker.mjs',
        'icons/icon.svg',
        'icons/icon-192.png',
        'i18n/de.json',
        'i18n/fr.json',
        'i18n/it.json',
      ];
      for (const rel of required) {
        const full = path.join(tmpDir, rel);
        assert.equal(fs.existsSync(full), true, `missing build output: ${rel}`);
        assert.ok(fs.statSync(full).size > 0, `empty build output: ${rel}`);
      }

      const html = fs.readFileSync(path.join(tmpDir, 'index.html'), 'utf8');
      assert.equal(/https?:\/\//i.test(html), false, 'index.html must not contain external CDN links');
      assert.ok(html.includes('src="main.js"'));
      assert.ok(html.includes('href="styles/app.css"'));
      assert.ok(html.includes('href="styles/maplibre-gl.css"'));

      const server = JSON.parse(fs.readFileSync(path.join(REPO_ROOT, 'shared/server.json'), 'utf8')) as {
        engine: string;
      };
      const mainJs = fs.readFileSync(path.join(tmpDir, 'main.js'), 'utf8');
      assert.ok(mainJs.includes(server.engine), 'main.js must inline default server URL from shared/server.json');

      for (const lang of ['de', 'fr', 'it']) {
        const dict = JSON.parse(fs.readFileSync(path.join(tmpDir, 'i18n', `${lang}.json`), 'utf8')) as Record<
          string,
          string
        >;
        assert.ok(Object.keys(dict).length > 100, `expected populated ${lang}.json`);
      }

      const manifest = JSON.parse(fs.readFileSync(path.join(tmpDir, 'manifest.webmanifest'), 'utf8')) as {
        name: string;
        icons: unknown[];
      };
      assert.equal(manifest.name, 'Santiago');
      assert.ok(manifest.icons.length >= 3);
    } finally {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });
});
