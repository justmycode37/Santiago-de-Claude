// Only the shared engine draws in 3D (docs/map-3d-plan.md): node tools/check-one-renderer.mts (a part of `npm run check`).
// An app hands it a surface. Shaders, graphics pipelines and other map or 3D libraries do not come back into the apps.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const root = path.dirname(import.meta.dirname);
const shader = /\.(metal|glsl|vert|frag|slang|wgsl|hlsl|spv)$/;
const code = /\.([cm]?[jt]sx?|swift|kt|kts|java|cpp|cc|c|h|mm|m|gradle|toml|json|yml|pbxproj)$/;
const renderers: [RegExp, RegExp][] = [
  [/^(apps\/|package\.json$)/, /maplibre|mapbox-gl/i],
  [
    /^apps\/ios\//,
    /\bimport (MetalKit|SceneKit|RealityKit|ModelIO)\b|MTLRenderPipeline|MTLLibrary|\bSCN(View|Scene|Node)\b/,
  ],
  [
    /^apps\/android\//,
    /\bGLES[123]\d\b|GLSurfaceView|\beglCreate|<(GLES|EGL|vulkan)\/|com\.google\.android\.filament|sceneform/,
  ],
  [
    /^(apps\/web\/|package\.json$)/,
    /\bcreateShader\b|\bcreateRenderPipeline\b|\bdrawElements\b|\bdrawArrays\b|["']three["'/]|three\.module/,
  ],
];
// A website of its own, which has nothing to do with the map.
const others = /^apps\/web\/profile-website\//;

const files = execFileSync('git', ['ls-files', '-z', 'apps', 'package.json'], {
  cwd: root,
  encoding: 'utf8',
  maxBuffer: 1 << 26,
})
  .split('\0')
  .filter((file) => file && !others.test(file) && fs.existsSync(path.join(root, file)));
const found: string[] = [];
for (const file of files) {
  if (shader.test(file)) found.push(`${file}: a shader`);
  if (!code.test(file)) continue;
  const rules = renderers.filter(([where]) => where.test(file));
  if (!rules.length) continue;
  const lines = fs.readFileSync(path.join(root, file), 'utf8').split('\n');
  for (const [, what] of rules)
    lines.forEach((line, i) => {
      const hit = what.exec(line);
      if (hit) found.push(`${file}:${i + 1}: ${hit[0].trim()}`);
    });
}
if (found.length) {
  console.error(
    'The shared engine (engine/rust/crates/map) draws everything in 3D; this belongs there:\n' + found.join('\n'),
  );
  process.exitCode = 1;
} else console.log(`${files.length} files of the apps, and no renderer among them`);
