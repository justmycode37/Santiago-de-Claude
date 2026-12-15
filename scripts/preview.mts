// Give a second, already built Pages app its own install identity. All URLs
// (including its service worker) stay relative to the preview directory.
import fs from 'node:fs';
import path from 'node:path';

const dir = process.argv[2];
if (!dir) throw new Error('Expected a preview build directory');
const manifest = path.join(dir, 'manifest.webmanifest');
const app = JSON.parse(fs.readFileSync(manifest, 'utf8'));
app.name = app.short_name = 'Santiago Preview';
delete app.id; // Defaults to the resolved start URL, including the Pages project and preview paths.
fs.writeFileSync(manifest, JSON.stringify(app, null, 2) + '\n');
const index = path.join(dir, 'index.html');
fs.writeFileSync(index, fs.readFileSync(index, 'utf8')
  .replace('<title>Santiago</title>', '<title>Santiago Preview</title>')
  .replace('name="apple-mobile-web-app-title" content="Santiago"', 'name="apple-mobile-web-app-title" content="Santiago Preview"'));

// A preview kept open on a phone can outlive several deployments.
const entry = /\bmain-[A-Z2-7]{8}\.js\b/.exec(fs.readFileSync(index, 'utf8'))?.[0];
if (!entry) throw new Error('Missing preview entry script');
fs.writeFileSync(path.join(dir, 'preview-build.txt'), entry);
