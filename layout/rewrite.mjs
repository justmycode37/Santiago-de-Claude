// Changes the paths written in files: only those that name something the old tree really had. What a path means depends on
// where it is written (`means()`): in an app's code "ski/areas.json" is an address on the website, in tools/ it is a folder here.
import path from 'node:path';
import { DATA, SPLIT, moved as goes } from './map.mjs';
const P = path.posix;
const DATA_TOPS = new Set([...DATA, 'icons', 'demo', 'preview', 'profile-website']);
const CODE_TOPS = new Set(['src', 'scripts', 'tools', 'kante', 'ios', 'android', 'android-web', 'livemap', 'deploy', 'docs', 'archive', '.github']);

/** `start`: the last commit before the move, in which the archive still is. */
export function rewriter(files, start) {
  const archiveUrl = `https://github.com/justmycode37/Santiago-de-Claude/blob/${start}/`;
  // (a branch may have files the table does not know: they stay where they are)
  const moved = (f) => { try { return goes(f); } catch { return f; } };
  const all = [...files].sort(), set = new Set(all), dirs = new Set();
  for (const f of all) for (let d = P.dirname(f); d !== '.'; d = P.dirname(d)) dirs.add(d + '/');
  const top = new Set(all.filter((f) => !f.includes('/')));
  const from = (h) => { // (the files whose path starts with h)
    let a = 0, b = all.length;
    while (a < b) { const m = (a + b) >> 1; if (all[m] < h) a = m + 1; else b = m; }
    let e = a;
    while (e < all.length && all[e].startsWith(h)) e++;
    return [a, e];
  };
  const memo = new Map();
  /** A path of the old tree, or the beginning of one ("tools/test_", "data/ch/") → the same in the new one; undefined: it names nothing; null: archived. */
  function where(h) {
    if (memo.has(h)) return memo.get(h);
    let out;
    if (set.has(h)) out = moved(h);
    else if (SPLIT[h] ?? SPLIT[h + '/']) out = h.endsWith('/') ? SPLIT[h] : SPLIT[h + '/'].slice(0, -1);
    else {
      const [a, e] = from(h), heads = new Set();
      for (let i = a; i < e && heads.size < 2; i++) {
        const to = moved(all[i]), rest = all[i].slice(h.length);
        heads.add(to === null ? null : to.endsWith(rest) ? to.slice(0, to.length - rest.length) : undefined);
      }
      out = heads.size === 1 ? [...heads][0] : undefined;
    }
    memo.set(h, out);
    return out;
  }
  const isThere = (h) => set.has(h) || dirs.has(h.endsWith('/') ? h : h + '/');
  /** The path as written: found whole, or by its longest beginning that is a folder ("kante/data/secrets/otd.json", "stations3d/<key>.js"). */
  function find(h) {
    const whole = where(h);
    if (whole !== undefined) return [whole, h];
    for (let d = h.replace(/[^/]*$/, ''); d; d = d.replace(/[^/]*\/$/, '')) {
      const to = where(d);
      if (to !== undefined) return [to === null ? null : to + h.slice(d.length), d];
      if (dirs.has(d)) return [undefined, d];
    }
    return [undefined, ''];
  }

  /** What a file's paths may mean. */
  function means(file) {
    const web = /^(src|icons|demo|preview|profile-website)\/|^[^/]+\.(css|html|webmanifest)$|^config\.example\.js$|^tsconfig\.json$/.test(file), build = file === 'scripts/build.mts'; // (the build names its files from the app's folder)
    const test = /^tools\/(test_[^/]*\.mts|test-util\.mts)$/.test(file);
    const app = /^(ios\/Santiago|ios\/SantiagoTests|android\/(app|compat|protocol|web-extra)|android-web)\//.test(file) || file === 'android/tools/assets.mjs';
    // (in the apps' own code a path in quotes is an address or an asset's name; in lists "ski/laax" is a key)
    return { web: web || build, test, data: !web && !test && !app && !file.endsWith('.json'), code: app && !/Tests?\/|\/test\/|\.gradle$|\.mjs$/.test(file) };
  }

  const TOKEN = /(?<![\w$@%~.\-/\\}:])((?:\.{1,2}\/)*)([A-Za-z_.][\w.\-]*(?:\/[\w.\-@+]*)*)/g;
  // join(ROOT, 'stations3d', …), ROOT / 'ski', File(root, "x")
  const PIECES = /(\b(?:ROOT|root|ROOT_DIR|REPO|repo)\b\s*[,/]\s*)((['"])[\w.\-]+\3(?:\s*[,/]\s*(['"])[\w.\-]+\4)*)/g;
  const READS = /(?:readFileSync|readdirSync|existsSync|statSync|\bread|\bjson(?:<[^()]*>)?|\brdJson|\brd|\bfile|\bfilesOf|\bnoted)\(\s*['"`]$|\bROOT,\s*['"`]$/;

  function text(file, body, note = () => {}) {
    const m = means(file), dir = P.dirname(file) === '.' ? '' : P.dirname(file) + '/', to = moved(file), toDir = P.dirname(to) === '.' ? '' : P.dirname(to) + '/';
    const isMd = file.endsWith('.md');
    const written = (now, old) => {
      // (in the web app's own files a path is from the app's folder, as it was from the repository's)
      if (m.web && now.startsWith('apps/web/')) return now.slice('apps/web/'.length);
      return now;
    };
    body = body.replace(PIECES, (all_, head, list) => {
      if (m.web) return all_;
      const parts = [...list.matchAll(/(['"])([\w.\-]+)\1/g)].map((x) => x[2]), q = list[0];
      for (let n = parts.length; n; n--) {
        const h = parts.slice(0, n).join('/');
        if (!isThere(h)) continue;
        const now = where(dirs.has(h + '/') && !set.has(h) ? h + '/' : h)?.replace(/\/$/, '');
        if (!now || now === h) return all_;
        // (only the first piece changes, where the rest is the same)
        const rest = parts.slice(1, n).join('/'), first = rest && now.endsWith('/' + rest) ? now.slice(0, -rest.length - 1) : null;
        note(h, now);
        if (n === 1 || first) return head + list.replace(`${q}${parts[0]}${q}`, `${q}${first ?? now}${q}`);
        return head + list.replace(new RegExp(`^(?:\\s*[,/]?\\s*(['"])[\\w.\\-]+\\1){${n}}`), `${q}${now}${q}`);
      }
      return all_;
    });
    // Windows: android\tools\Build-LocalApk.ps1, Set-Location android
    if (/\.(ps1|md)$/.test(file)) body = body.replace(/(?<![\w\\\/.])(android-web|android|ios)(\\(?=[A-Za-z]))|(?<=\bSet-Location )(android-web|android|ios)(?=\s)/g, (all_, a, _, b) => { note(all_, `apps\\${a ?? b}`); return `apps\\${all_}`; });
    // npm ci --prefix android, working-directory: android, cd ios
    body = body.replace(/((?:--prefix|working-directory:|\bcd) )(android-web|android|ios|kante\/proto|kante)(?=[\s`;&)]|$)/gm, (all_, head, d) => { const now = where(d + '/').replace(/\/$/, ''); note(d, now); return head + now; });
    return body.replace(TOKEN, (whole, dots, rest, at) => {
      const tail = /[.\-,]+$/.exec(rest)?.[0] ?? '', h = rest.slice(0, rest.length - tail.length), before = body.slice(Math.max(0, at - 60), at);
      if (!h || h === '.' || (h.endsWith('.html') && body[at + whole.length] === '?')) return whole; // (with a question it is an address)
      if (/#include\s*<$/.test(before) || /^kante\/v1\b/.test(h) || (/^models\/hf\b/.test(h) && /['"`]$/.test(before)) || (m.code && !dots && (/\.(kt|swift|java)$/.test(file) ? /["']$/ : /["'`]$/).test(before))) return whole;
      const back = (s) => s + tail, link = isMd && /\]\($/.test(before);
      if (dots || link) { // from the file's own folder
        const abs = P.normalize(dir + dots + h) + (h.endsWith('/') && !P.normalize(dir + dots + h).endsWith('/') ? '/' : '');
        if (abs.startsWith('..') || !isThere(abs)) {
          if (!dots || abs.startsWith('..')) return whole;
          const [now, by] = find(abs);
          if (now === undefined || !by || by.split('/').length < 2 || !dots.includes('..')) return whole;
          if (now === null) return whole;
          const rel = P.relative(toDir, now) || '.';
          return back(rel + (h.endsWith('/') ? '/' : ''));
        }
        const now = where(set.has(abs) || abs.endsWith('/') ? abs : abs + '/');
        if (now === undefined) return whole;
        if (now === null) { note(abs, 'archive'); return back(archiveUrl + abs); }
        let rel = P.relative(toDir || '.', now) || '.';
        if (h.endsWith('/')) rel += '/';
        if (dots.startsWith('./') && !rel.startsWith('.')) rel = './' + rel;
        else if (dots && !isMd && !rel.startsWith('.')) rel = './' + rel;
        if (rel === dots + h) return whole;
        note(abs, now);
        return back(rel);
      }
      // (in kante/ its engine/ is written from kante/ itself: the README's commands, fetch-data.sh)
      if (/^kante\//.test(file) && /^engine\/(crates|target|Cargo|src)\b/.test(h)) { note(h, 'rust'); return back(h.replace(/^engine/, 'rust')); }
      const seg = h.split('/')[0], isDir = h.includes('/');
      if (!isDir && !(top.has(h) && /\.(css|js|html|mts|json|webmanifest)$/.test(h))) return whole;
      const isData = isDir ? DATA_TOPS.has(seg) || seg === 'data' : !/^(package(-lock)?|tsconfig)\.json$/.test(h);
      if (isDir && !CODE_TOPS.has(seg) && !DATA_TOPS.has(seg) && seg !== 'data') return whole;
      if (!isDir && (h === 'tsconfig.json' || (/^(index|demo)\.html$/.test(h) && !(m.test && READS.test(before))))) return whole;
      // (an app's own src/, with a name that is only known when it runs: File("src/$build/res/…") in an Android test; and the engine's src/ffi.rs)
      if (seg === 'src' && ((/^(android|android-web|ios|kante)\//.test(file) && h === 'src/' && /^[$\\{<]/.test(body.slice(at + whole.length))) || /\.rs$/.test(h))) return whole;
      // Something of the file's own surroundings has that path: that one is meant (scripts/dev.sh in ios/, src/main in an Android module)
      if (!isThere(h) || seg === 'docs' || seg === 'tools' || seg === 'scripts') for (let d = dir; d; d = d.replace(/[^/]*\/$/, '')) {
        if (isThere(d + h)) return whole;
        if (!isThere(h) && where(h) === undefined && dirs.has(d + seg + '/')) return whole;
      }
      if (isData) {
        for (let d = dir; d; d = d.replace(/[^/]*\/$/, '')) if (dirs.has(d + seg + '/')) return whole;
        if (m.test ? !READS.test(before) : !m.data && !/RepoFiles\.\w+\("$/.test(before)) return whole;
      }
      if (m.test && seg === 'src' && !READS.test(before) && !/^\s*(\/\/|\*|\/\*)/.test(body.slice(body.lastIndexOf('\n', at) + 1, at + 1)) && /['"`]$/.test(before)) return whole; // (names in the build's answers)
      const [now, by] = find(h);
      if (now === undefined) return whole;
      if (now === null) { note(h, 'archive'); return whole; }
      const out = written(now, h);
      if (out === h) return whole;
      note(h, out);
      return back(out);
    });
  }
  return { text, where, find, isThere, set, dirs };
}
