// All code in one form: npm run format, or npm run format:check to only ask (GitHub does: .github/workflows/format.yml).
// One formatter per language, each at the version written here, fetched once and checked by its hash. Their settings lie where editors
// look for them: biome.json, ruff.toml, engine/rust/rustfmt.toml, apps/ios/.swiftformat, apps/android/.editorconfig.
//   node tools/format.mts [--check [--changed]] [ts|rust|swift|kotlin|java|python|shell …]
// Left alone: what a program wrote (`linguist-generated` in .gitattributes), data/ and the fixtures in shared/.
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { execFileSync, spawn } from 'node:child_process';

const ROOT = path.dirname(import.meta.dirname),
  CACHE = path.join(ROOT, 'node_modules/.cache/format');
const HERE = `${process.platform}-${process.arch}`;
type Tool = { from: string; run: string; files: Record<string, [name: string, sha256: string]> };
const TOOLS = {
  biome: {
    from: 'biomejs/biome/releases/download/%40biomejs%2Fbiome%402.6.12',
    run: 'biome',
    files: {
      'win32-x64': ['biome-win32-x64.exe', '4079a3bdc2b0eac898ac626831b779bd8547236a10cbbbe2138a005b2e9f3ecd'],
      'linux-x64': ['biome-linux-x64', 'd28f1c467655b1e1dd0a90e3459d6f954c50a9e9f463838042fd82ddb2dee400'],
      'darwin-arm64': ['biome-darwin-arm64', '5cbf5433d99a00f836d6082067acd1d39a973a12fb726617e4e28756ad0d93ff'],
    },
  },
  swiftformat: {
    from: 'nicklockwood/SwiftFormat/releases/download/0.64.8',
    run: 'swiftformat',
    files: {
      'win32-x64': ['SwiftFormat.amd64.msi', '4f868064207dcabe966d864a6152dfa8feb7cba4a031b3659fdd335abcdcb075'],
      'linux-x64': ['swiftformat_linux.zip', '948ceac1e546861725c884027d67af936ceeea0e28ef52d269893e625559ce32'],
      'darwin-arm64': ['swiftformat.zip', '0e72c4bbd35c795723fcb1d9baf672eecac1a9569fed1bd8afc2f79f0c0ce67b'],
    },
  },
  ktfmt: {
    from: 'facebook/ktfmt/releases/download/v0.65.1',
    run: 'ktfmt',
    files: {
      'win32-x64': [
        'ktfmt-windows-x86_64-0.65.1.zip',
        'fd509b1ec262bf655d1b9e7619eb3ffb457dd0cd2c9296f547dbfce8b729bf7a',
      ],
      'linux-x64': [
        'ktfmt-linux-x86_64-0.65.1.tar.gz',
        '3793d49fd547cc83c78722167f515ee63b46b5cff5bccd48b50a8aa9502b9e2a',
      ],
      'darwin-arm64': [
        'ktfmt-macos-aarch64-0.65.1.tar.gz',
        '693acc38e0f922e74560f2fde43b5b2af9ff7a9070fcc79401cd49c5cce9fa66',
      ],
    },
  },
  gjf: {
    from: 'google/google-java-format/releases/download/v2.0.0',
    run: 'google-java-format',
    files: {
      'win32-x64': [
        'google-java-format_windows-x86-64.exe',
        '6e757021d3b5a8133ca3b5b1915c4cf38dc46ad0886bc9059fcc2ccb7b6036e5',
      ],
      'linux-x64': [
        'google-java-format_linux-x86-64',
        'c351f587e6dd1f11836be7296894ea2ab3bd91847dbd14101f4f04d390380fe9',
      ],
      'darwin-arm64': [
        'google-java-format_darwin-arm64',
        '04b13ad486bcc29ef64f7168c2d3eb330e73ae458610ba5bcf44f6018b655dc4',
      ],
    },
  },
  ruff: {
    from: 'astral-sh/ruff/releases/download/0.17.8',
    run: 'ruff',
    files: {
      'win32-x64': [
        'ruff-x86_64-pc-windows-msvc.zip',
        'ed862f3aa59beac013c20006dc283b2b8db9ffe2eae04d2fbe36e2ada9c2bed0',
      ],
      'linux-x64': [
        'ruff-x86_64-unknown-linux-gnu.tar.gz',
        'eb8f0373b712c82e328f85665d1db98ca3442c7e3a7bf6ba64bc9cbaaf94d5d5',
      ],
      'darwin-arm64': [
        'ruff-aarch64-apple-darwin.tar.gz',
        '4a03725c823daa642e533db3a50b8d76b11149626ec39b0bcc1ad4b356704f5b',
      ],
    },
  },
  shfmt: {
    from: 'mvdan/sh/releases/download/v3.15.0',
    run: 'shfmt',
    files: {
      'win32-x64': [
        'shfmt_v3.15.0_windows_amd64.exe',
        '78a8d36b2e43fb791f47e34a8185f0252da0111dba89f86bc66482d0815859a5',
      ],
      'linux-x64': ['shfmt_v3.15.0_linux_amd64', 'f2492d84c0608cccadabf7b1f94f0b669352f17c5d19ecac5f1418b6835f5e41'],
      'darwin-arm64': [
        'shfmt_v3.15.0_darwin_arm64',
        'f47c095e05b61181986ae2043ff5025b6b7232ac194a75f519ab3f8e364653a9',
      ],
    },
  },
} satisfies Record<string, Tool>;

// The program's place on this computer: fetched, checked and unpacked the first time.
async function tool(name: keyof typeof TOOLS) {
  const { from, run, files } = TOOLS[name] as Tool,
    [file, sha256] = files[HERE] ?? [];
  if (!file) throw new Error(`${name}: no program for ${HERE} in tools/format.mts`);
  const dir = path.join(CACHE, sha256.slice(0, 16)),
    exe = process.platform === 'win32' ? '.exe' : '';
  const find = () =>
    fs
      .readdirSync(dir, { recursive: true, withFileTypes: true })
      .find(
        (f) =>
          f.isFile() &&
          (f.name === file ? !/\.(zip|gz|msi)$/.test(file) : f.name.replace(/_linux(_aarch64)?$/, '') === run + exe),
      );
  if (!fs.existsSync(dir)) {
    const got = await fetch(`https://github.com/${from}/${file}`);
    if (!got.ok) throw new Error(`${file}: ${got.status}`);
    const bytes = Buffer.from(await got.arrayBuffer());
    if (createHash('sha256').update(bytes).digest('hex') !== sha256)
      throw new Error(`${file} is not the file whose hash is in tools/format.mts`);
    const at = `${dir}.${process.pid}`,
      down = path.join(at, file);
    fs.mkdirSync(at, { recursive: true });
    fs.writeFileSync(down, bytes, { mode: 0o755 });
    if (file.endsWith('.msi')) execFileSync('msiexec', ['/a', down, '/qn', `TARGETDIR=${path.join(at, 'program')}`]);
    else if (file.endsWith('.zip') && process.platform === 'linux') execFileSync('unzip', ['-q', down, '-d', at]);
    else if (/\.(zip|gz)$/.test(file))
      execFileSync(process.platform === 'win32' ? `${process.env.SystemRoot}\\System32\\tar.exe` : 'tar', [
        '-xf',
        down,
        '-C',
        at,
      ]);
    fs.renameSync(at, dir);
  }
  const found = find();
  if (!found) throw new Error(`${name}: no program in ${dir}`);
  return path.join(found.parentPath, found.name);
}

// rustfmt comes with Rust, and is another one with each: that of this one (the one that is there, or rustup fetches it).
const RUST = { version: '1.100.0', commit: '0ef1bc386' };
function rustfmt() {
  try {
    if (execFileSync('rustfmt', ['--version'], { stdio: 'pipe' }).toString().includes(RUST.commit)) return ['rustfmt'];
  } catch {
    /* not there */
  }
  try {
    execFileSync('rustup', ['toolchain', 'install', RUST.version, '--profile', 'minimal', '--component', 'rustfmt'], {
      stdio: 'pipe',
    });
  } catch (e) {
    throw new Error(`rust: no rustfmt of Rust ${RUST.version}, and rustup did not fetch it (https://rustup.rs)`, {
      cause: e,
    });
  }
  return ['rustup', 'run', RUST.version, 'rustfmt'];
}

// name: the files' ends, the program, what to say to write and to ask, how many files at once (0: it is given none, it finds them itself)
type Language = { ends: string[]; tool: keyof typeof TOOLS | 'rustfmt'; write: string[]; check: string[] };
const LANGUAGES: Record<string, Language> = {
  ts: {
    ends: ['ts', 'mts', 'cts', 'js', 'mjs', 'css'],
    tool: 'biome',
    write: ['format', '--write'],
    check: ['format', '--max-diagnostics=20'],
  },
  rust: {
    ends: ['rs'],
    tool: 'rustfmt',
    write: ['--edition', '2021', '--config-path', 'engine/rust'],
    check: ['--check', '-l', '--edition', '2021', '--config-path', 'engine/rust'],
  },
  swift: {
    ends: ['swift'],
    tool: 'swiftformat',
    write: ['--quiet', '--cache', 'ignore'],
    check: ['--lint', '--quiet', '--cache', 'ignore'],
  },
  kotlin: {
    ends: ['kt', 'kts'],
    tool: 'ktfmt',
    write: ['--kotlinlang-style', '--enable-editorconfig', '--do-not-remove-unused-imports', '--quiet'],
    check: [
      '--kotlinlang-style',
      '--enable-editorconfig',
      '--do-not-remove-unused-imports',
      '--dry-run',
      '--set-exit-if-changed',
    ],
  },
  java: {
    ends: ['java'],
    tool: 'gjf',
    write: ['--aosp', '--skip-removing-unused-imports', '--replace'],
    check: ['--aosp', '--skip-removing-unused-imports', '--dry-run', '--set-exit-if-changed'],
  },
  python: {
    ends: ['py'],
    tool: 'ruff',
    write: ['format', '--force-exclude'],
    check: ['format', '--check', '--force-exclude'],
  },
  shell: { ends: ['sh'], tool: 'shfmt', write: ['-i', '2', '-ci', '-w'], check: ['-i', '2', '-ci', '-l'] },
};

function filesOf({ ends }: Language) {
  const git = (args: string[], input?: string) =>
    execFileSync('git', args, { cwd: ROOT, input, maxBuffer: 1 << 26 })
      .toString()
      .split('\0');
  const all = git([
    'ls-files',
    '-z',
    '-co',
    '--exclude-standard',
    '--',
    ...ends.map((e) => `*.${e}`),
    ':!data',
    ':!shared/example-trips',
    ':!shared/example-fares',
    ':!shared/ar-cases',
  ]).filter((f) => f && (!changed || changed.has(f)) && fs.existsSync(path.join(ROOT, f)));
  if (!all.length) return [];
  const told = git(['check-attr', '-z', '--stdin', 'linguist-generated'], all.join('\0')),
    generated = new Set<string>();
  for (let i = 0; i + 2 < told.length; i += 3)
    if (told[i + 2] === 'true' || told[i + 2] === 'set') generated.add(told[i]);
  return [...new Set(all)].filter((f) => !generated.has(f));
}

const args = process.argv.slice(2),
  asks = args.includes('--check'),
  only = args.filter((a) => a !== '--check' && a !== '--changed');
if (args.includes('--changed') && !asks) throw new Error('--changed requires --check');
// Changes to formatters, their settings or which files are generated affect untouched files too.
const diff = args.includes('--changed') ? (await import('./pr-checks.mts')).changedFiles() : null;
function affectsAll(file: string) {
  if (['tools/format.mts', 'tools/pr-checks.mts', '.github/workflows/format.yml'].includes(file)) return true;
  return /^(\.gitattributes|\.gitignore|\.editorconfig|\.swiftformat|biome\.jsonc?|\.?ruff\.toml|\.?rustfmt\.toml|pyproject\.toml)$/.test(
    path.basename(file),
  );
}
const changed = diff && !diff.some(affectsAll) ? new Set(diff) : null;
for (const o of only) if (!LANGUAGES[o]) throw new Error(`${o}? One of: ${Object.keys(LANGUAGES).join(', ')}`);
const bad = await Promise.all(
  Object.entries(LANGUAGES)
    .filter(([name]) => !only.length || only.includes(name))
    .map(async ([name, language]) => {
      const files = filesOf(language),
        t = performance.now();
      if (!files.length) return false;
      const [program, ...first] = language.tool === 'rustfmt' ? rustfmt() : [await tool(language.tool)];
      let out = '',
        failed = false;
      const run = (some: string[]) =>
        new Promise<void>((done, stop) => {
          const p = spawn(program, [...first, ...(asks ? language.check : language.write), ...some], { cwd: ROOT });
          for (const s of [p.stdout, p.stderr]) s.on('data', (d) => (out += d));
          p.on('error', stop);
          p.on('close', (code) => {
            failed ||= code !== 0 || (asks && language.tool === 'shfmt' && out !== '');
            done();
          });
        });
      const hash = (f: string) =>
        createHash('sha1')
          .update(fs.readFileSync(path.join(ROOT, f)))
          .digest('hex');
      // Those a pass changed go through again: a few settle only the second time.
      for (let left = files, times = 0; left.length && times < 5; times++) {
        const before = left.map(hash);
        for (let i = 0; i < left.length; ) {
          const some: string[] = []; // (as many at once as a Windows command line takes)
          for (let length = 0; i < left.length && (length += left[i].length + 3) < 24_000; i++) some.push(left[i]);
          await run(some);
        }
        left = asks || failed ? [] : left.filter((f, i) => hash(f) !== before[i]);
        if (left.length && times === 4) {
          failed = true;
          out += `does not settle: ${left.join(' ')}`;
        }
      }
      console.log(
        `${failed ? 'NOT OK' : 'ok'}  ${name}: ${files.length} files, ${((performance.now() - t) / 1000).toFixed(1)} s${failed ? `\n${out.trim().split('\n').slice(0, 60).join('\n')}` : ''}`,
      );
      return failed;
    }),
);
if (bad.includes(true)) {
  if (asks) console.error('\nnpm run format puts it right.');
  process.exit(1);
}
