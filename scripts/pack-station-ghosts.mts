// The parts of every hand-made station model (stations3d/<key>.js) that the tilted map's glass stations are drawn with
// (src/station-ghost-parts.ts), as one JSON object by station to stdout: the build publishes each station's as
// station-ghosts-<hash>/<key>.json.
// A process of its own, like scripts/pack-platforms.mts, so `npm run dev` uses the src/station-ghost-parts.ts on disk.
//
//   node scripts/pack-station-ghosts.mts > station-ghosts.json
import fs from 'node:fs';
import vm from 'node:vm';
import { ghostParts, type GhostParts } from '../src/station-ghost-parts.ts';
import { stationModelKeys } from './build.mts';

const out: Record<string, GhostParts> = {};
for (const key of stationModelKeys()) {
  const sandbox = { window: {} as { STATION3D?: Record<string, StationModel> } };
  vm.runInNewContext(fs.readFileSync(new URL(`../stations3d/${key}.js`, import.meta.url), 'utf8'), sandbox);
  const model = sandbox.window.STATION3D?.[key];
  if (!model) throw new Error(`stations3d/${key}.js has no model "${key}"`);
  out[key] = ghostParts(model);
}
process.stdout.write(JSON.stringify(out));
