// GitHub checks out the proposed merge. Its first parent is the base branch.
// Count both sides of moves, including moves out of a checked directory.
import { execFileSync } from 'node:child_process';
import path from 'node:path';
import { sharedCopies } from './shared.mts';

export function changedFiles(): string[] {
  return execFileSync('git', ['diff', '--name-only', '--no-renames', '-z', 'HEAD^1', 'HEAD', '--'], {
    cwd: path.dirname(import.meta.dirname),
    maxBuffer: 1 << 26,
  })
    .toString()
    .split('\0')
    .filter(Boolean);
}

// Leave new or unrecognised inputs on the full path. The site publishes some
// Markdown verbatim, including the model notices in data/.
function scope(file: string) {
  if (file.endsWith('.md') && !file.startsWith('data/')) return 'skip';
  if (file.startsWith('apps/web/tests/') || file.startsWith('tools/')) return 'check';
  if (sharedCopies.has(file)) return 'check';
  if (file.startsWith('apps/android/')) return file === 'apps/android/tools/community-catalog.mjs' ? 'check' : 'skip';
  if (file.startsWith('apps/ios/')) {
    // Data builders, test_look_map and test_swift_texts.
    if (file.startsWith('apps/ios/scripts/') && file.endsWith('.mjs')) return 'check';
    return /\/(GroundStyle|JourneyMapLayer|SportMapParts)\.swift$|\/ground-colours\.json$/.test(file)
      ? 'check'
      : 'skip';
  }
  if (file.startsWith('deploy/') || /^\.github\/workflows\/(android|ios|engine)\.yml$/.test(file)) return 'skip';
  return 'build';
}

export function webChecks(files: string[]) {
  const scopes = new Set(files.map(scope));
  const build = scopes.has('build');
  return { build, check: build || scopes.has('check') };
}

if (import.meta.main) {
  const files = changedFiles();
  const { build, check } = webChecks(files);
  console.log(`docs=${files.every((f) => f.endsWith('.md'))}`);
  console.log(`build=${build}\ncheck=${check}`);
}
