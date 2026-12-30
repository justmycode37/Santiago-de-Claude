// Generate on the host before Xcode or SwiftPM enumerates its source directories.
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const ios = path.resolve(import.meta.dirname, '..');
const root = path.resolve(ios, '../..');
const readJSON = (file) => JSON.parse(fs.readFileSync(file, 'utf8'));
const pins = readJSON(path.join(ios, 'Santiago.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'));
const { location, state } = pins.pins.find((p) => p.identity === 'swift-protobuf');
const bufVersion = readJSON(path.join(root, 'package.json')).devDependencies['@bufbuild/buf'];
const version = (tool) => spawnSync(tool, ['--version'], { encoding: 'utf8' }).stdout?.trim();

function swiftPlugin() {
  if (process.env.PROTOC_GEN_SWIFT) return path.resolve(process.env.PROTOC_GEN_SWIFT);
  const name = 'protoc-gen-swift';
  if (version(name) === name + ' ' + state.version) return;
  // Keep the host build out of both the checkout and Xcode's package cache.
  const cache = path.join(os.homedir(), 'Library/Caches/Santiago', process.arch, state.revision);
  const binary = path.join(cache, name);
  if (fs.existsSync(binary)) return binary;
  fs.mkdirSync(cache, { recursive: true });
  const scratch = fs.mkdtempSync(path.join(cache, 'build-'));
  try {
    const run = (tool, args) => execFileSync(tool, args, { cwd: scratch, stdio: 'inherit' });
    run('git', ['clone', '--quiet', '--depth', '1', '--branch', state.version, location, '.']);
    const revision = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: scratch, encoding: 'utf8' }).trim();
    if (revision !== state.revision) throw new Error('SwiftProtobuf tag differs from Package.resolved');
    run('swift', ['build', '-c', 'release', '--product', name]);
    fs.renameSync(path.join(scratch, '.build/release', name), binary);
    return binary;
  } finally {
    fs.rmSync(scratch, { recursive: true, force: true });
  }
}

const cache = path.join(ios, '.cache');
fs.mkdirSync(cache, { recursive: true });
const tmp = fs.mkdtempSync(path.join(cache, 'swift-'));
try {
  const plugin = swiftPlugin();
  if (plugin) fs.symlinkSync(plugin, path.join(tmp, 'protoc-gen-swift'));
  const local = path.join(root, 'node_modules/.bin/buf');
  const buf = [local, 'buf'].find((tool) => version(tool) === bufVersion);
  const args = ['generate', '--template', path.join(ios, 'buf.gen.swift.yaml'), '--output', tmp];
  if (!buf) args.unshift('--yes', '--prefer-offline', '@bufbuild/buf@' + bufVersion);
  execFileSync(buf ?? 'npx', args, {
    cwd: path.join(root, 'engine/proto'),
    env: { ...process.env, PATH: tmp + path.delimiter + process.env.PATH },
    stdio: 'inherit',
  });
  // Atomic replacement allows the simulator and logic builds to run together.
  // Preserve timestamps on identical input so incremental builds stay warm.
  const source = path.join(tmp, 'engine.pb.swift');
  const target = path.join(ios, 'Santiago/Kante/Generated/engine.pb.swift');
  const bytes = fs.readFileSync(source);
  if (!bytes.length) throw new Error('Empty Swift protobuf output');
  if (!fs.existsSync(target) || !bytes.equals(fs.readFileSync(target))) {
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.renameSync(source, target);
    console.log('Generated ' + path.relative(root, target));
  }
} finally {
  fs.rmSync(tmp, { recursive: true, force: true });
}
