// platforms.js packed (src/platform-pack.ts) and zipped, to stdout: what the build publishes as platforms-<hash>.bin.
// The build runs it as a process of its own, so `npm run dev` packs with the src/platform-pack.ts on disk, not with the
// one it started with. The same platforms.js gives the same bytes: gzip of the zlib Node.js comes with, with no file
// name or time in its header.
//
//   node scripts/pack-platforms.mts > platforms.bin
import fs from 'node:fs';
import vm from 'node:vm';
import zlib from 'node:zlib';
import { packPlatforms } from '../src/platform-pack.ts';

const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
vm.runInNewContext(fs.readFileSync(new URL('../platforms.js', import.meta.url), 'utf8'), sandbox);
process.stdout.write(zlib.gzipSync(packPlatforms(sandbox.window.PLATFORM_DATA!), { level: 9 }));
