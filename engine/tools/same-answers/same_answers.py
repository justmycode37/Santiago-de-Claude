#!/usr/bin/env python3
"""Does an engine of another commit still answer everything the same? README.md says how to run it.

commits OLD NEW --data DIR   all of it on this machine
build | data | run | report  its steps, as .github/workflows/same-answers.yml runs them in parallel"""

import argparse, collections, contextlib, datetime as dt, hashlib, json, os, re, shutil, statistics, subprocess, sys, tempfile, time, urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / 'compare')]
from compare import _diff  # noqa: E402
from engines import Client, Said, Server  # noqa: E402
from kante_client import pb  # noqa: E402
from questions import ANSWERS, ASKS, CACHED, Questions, unix  # noqa: E402

METHOD = {c: m for m, c in CACHED.items()}
SAMPLES = 40  # differences written out in full, by part of the run
LEAST = 5  # so many real answers of each type at least, or nothing is proven of it
SETS = ('client', 'client-live', 'server', 'server-live')


# ---------------------------------------------------------------- what may differ


def estimated(q, old, new):
    """Where there was no answer, there is now one with estimated walks, said to be so; never for a way without stairs."""
    if q.method != 'Plan' or old.kind not in ('none', 'servers') or new.kind != 'done':
        return False
    asked = read(ASKS, 'Plan', q.request)
    if asked is None or asked.options.stairs == pb.STAIRS_NEVER or asked.options.wheelchair:
        return False
    said = read(ANSWERS, 'Plan', new.data)
    walks = [[leg.walk for leg in j.legs if leg.HasField('walk')] for j in said.journeys]
    return bool(walks) and all(any(w.approximate for w in ws) for ws in walks)


def equally_good(q, old, new):
    """Guesses with the very same score in another order; of the last score perhaps others, where the list is cut at five."""
    if q.method != 'Identify' or (old.kind, new.kind, old.code, old.live) != ('done', 'done', new.code, new.live):
        return False
    a, b = (read(ANSWERS, 'Identify', s.data) for s in (old, new))
    if a is None or b is None or [c.score for c in a.candidates] != [c.score for c in b.candidates]:
        return False
    cut = a.candidates[-1].score if len(a.candidates) == 5 else None
    sure = [sorted(c.SerializeToString(deterministic=True) for c in m.candidates if c.score != cut) for m in (a, b)]
    for m in (a, b):
        m.ClearField('candidates')
    return sure[0] == sure[1] and a.SerializeToString(deterministic=True) == b.SerializeToString(deterministic=True)


# Each with its reason. Whatever is not here fails.
INTENDED = {
    'estimated walks': (
        estimated,
        'engine/local-answers (#860): without a piece of the map a plan is answered with estimated walks, not left without an answer',
    ),
    'equally good guesses': (
        equally_good,
        'Identify puts vehicles with the same score in no fixed order, also when the same program is asked twice',
    ),
}

# Not a part of an answer: how long it took, and which program it was.
APART = {'Plan': ['took_ms'], 'GetMeta': ['commit', 'release']}

# To see that differences are found (`build --fault`): small faults, each in answers of another type. Never committed as code.
FAULTS = [
    (
        'crates/answer/src/state.rs',
        r'(ACCESS_BUFFER_S: Secs = )30;',
        r'\g<1>31;',
        'a second more to the platform: plans',
    ),
    ('crates/answer/src/moment.rs', r'"time out of range"', '"time is out of range"', 'other words: refusals'),
    ('crates/answer/src/answers.rs', r'before\.map_or\(120,', 'before.map_or(180,', 'a minute more of the past: due'),
]


# ---------------------------------------------------------------- comparing


class Asked(collections.namedtuple('Asked', 'type method request mode')):
    pass


def read(of, method, data):
    try:
        return of[method].FromString(data)
    except Exception:  # (what is asked may be no message at all)
        return None


def plain(method, data):
    """The answer without what is apart, and as bytes: all else counts, also a field that this tool does not know."""
    kind = {'Said': pb.JourneySaid}.get(method) or ANSWERS.get(method)
    if not kind or method == 'Prepare':
        return None, data
    m = kind.FromString(data)
    for f in APART.get(method, []):
        m.ClearField(f)
    return m, m.SerializeToString(deterministic=True)


def as_json(m):
    from google.protobuf import json_format

    return json_format.MessageToDict(m, preserving_proto_field_name=True) if m is not None else {}


def differences(q, old, new):
    """What differs, as lines to read; none: they are the same."""
    a, b = ((s.kind, s.code, s.live) for s in (old, new))
    if a != b:
        return [f'{" ".join(map(str, a))} | {" ".join(map(str, b))}  {new.data[:200] if new.kind == "refused" else ""}']
    if old.kind != 'done':
        return [] if old.data == new.data else [f'said: {old.data[:200]!r} | {new.data[:200]!r}']
    try:
        (m, x), (n, y) = plain(q.method, old.data), plain(q.method, new.data)
    except Exception as e:
        return [] if old.data == new.data else [f'not a message: {e}']
    if x == y:
        return []
    lines = [f'{p}: {json.dumps(v)[:160]} | {json.dumps(w)[:160]}' for p, v, w in _diff(as_json(m), as_json(n))]
    return lines or [f'a field this tool does not know, or its encoding: {len(x)} | {len(y)} bytes']


class Pair:
    """The two engines, asked in turns: once the one is first, once the other."""

    def __init__(self, old, new, out, name):
        self.engines, self.n, self.rows, self.samples, self.name = (old, new), 0, collections.defaultdict(list), 0, name
        self.out = open(out / f'{name}.differences.txt', 'w', encoding='utf-8')
        self.looks = []

    def ask_one(self, e, method, request, mode):
        if mode == 'prepare':
            e.call('prepare', request)
            return Said('none')
        if mode == 'locked':
            return e.call('locked', request)
        return e.ask(method, request, mode)

    def look(self, method, q):
        """What the questions are made of: it is asked of both all the same, so that both have been asked the same."""
        return self.both('places looked up', method, q)

    def both(self, type_, method, q, mode='files'):
        request = q if isinstance(q, bytes) else q.SerializeToString()
        self.n += 1
        said = [None, None]
        for i in (0, 1) if self.n % 2 else (1, 0):
            said[i] = self.ask_one(self.engines[i], method, request, mode)
        old, new = said
        asked = Asked(type_, METHOD.get(method, method), request, mode)
        lines = differences(asked, old, new)
        why = next((name for name, (is_it, _) in INTENDED.items() if lines and is_it(asked, old, new)), None)
        answer = read(ANSWERS, asked.method, old.data) if old.kind == 'done' and asked.method in ANSWERS else None
        kind = 'empty' if asked.method == 'Plan' and answer is not None and not answer.journeys else old.kind
        self.rows[type_].append(
            (kind, bool(lines), why, *(x for s in said for x in (s.ms, s.own_mb, s.rss_mb, s.files)))
        )
        if lines and not why:
            self.write(asked, method, lines)
        return answer

    def write(self, q, method, lines):
        self.samples += 1
        if self.samples > SAMPLES:
            return
        shown = read(ASKS, q.method, q.request)
        text = json.dumps(as_json(shown), ensure_ascii=False)[:1500] if shown is not None else q.request[:200].hex()
        more = f'\n    … and {len(lines) - 25} more' if len(lines) > 25 else ''
        print(f'[{self.name} {self.n}] {q.type}: {method} ({q.mode}) {text}', file=self.out)
        print('    old | new\n    ' + '\n    '.join(lines[:25]) + more + '\n', file=self.out, flush=True)

    def pause(self, ms):
        for e in self.engines:
            e.call('pause', ms)


def run(args):
    out, own, data = Path(args.out), Path(args.own), Path(args.data)
    data = own if (own / 'about.json').exists() else data
    about = json.loads((data / 'about.json').read_text())
    out.mkdir(parents=True, exist_ok=True)
    name, clock = f'{args.set}-{args.part}', about['clock']
    is_client, is_live, tmp = args.set.startswith('client'), args.set.endswith('live'), Path(tempfile.mkdtemp())
    engines = []
    for side, programs in (('old', Path(args.old)), ('new', Path(args.new))):
        its = lambda what, side=side: d if (d := own / f'{what}-{side}').is_dir() else data / what
        if is_client:
            live = its('live') if is_live else None
            engines.append(Client(programs.resolve() / 'libkante_client.so', its('client'), tmp / side, live, clock))
        else:
            siri = data / 'made-up.siri.xml' if is_live else None
            log = out / f'{name}.{side}.log'
            engines.append(Server(programs.resolve() / 'kante', its('server'), clock, siri, log))
    pair, t0 = Pair(*engines, out, name), time.monotonic()
    if not is_client:
        pair.both('meta', 'GetMeta', pb.MetaRequest())
    asked, till = 0, t0 + args.minutes * 60
    for i in Questions(f'{args.seed}/{name}', about, pair.both, pair.look, is_client, is_live).run(args.questions):
        if time.monotonic() > till:
            break
        asked = i + 1
        if is_client and i % 12 == 11:  # nobody asks for a while: it rests, and now and then sleeps
            pair.pause(6_000 if i % 60 != 59 else 70_000)
    for e in engines:
        with contextlib.suppress(Exception):
            e.close()
    result = {'name': name, 'set': args.set, 'asked': asked, 'wanted': args.questions, 'rows': pair.rows}
    file = 'libkante_client.so' if is_client else 'kante'
    result['programs'] = [hashlib.sha256((Path(p) / file).read_bytes()).hexdigest()[:12] for p in (args.old, args.new)]
    result['seconds'] = round(time.monotonic() - t0)
    (out / f'{name}.json').write_text(json.dumps(result))
    bad = sum(r[1] and not r[2] for rows in pair.rows.values() for r in rows)
    print(f'{name}: {pair.n} asked of both in {result["seconds"]} s, {bad} differ')
    shutil.rmtree(tmp, ignore_errors=True)


# ---------------------------------------------------------------- the report


def report(args):
    parts = [json.loads(f.read_text()) for f in sorted(Path(args.results).rglob('*.json'))]
    lines, failed, total, bad, meant = [], [], 0, 0, collections.Counter()
    if len(parts) != args.parts:
        failed.append(f'{len(parts)} of {args.parts} parts of the run have a result')
    for s in SETS:
        by = collections.defaultdict(list)
        for p in (p for p in parts if p['set'] == s):
            for t, rows in p['rows'].items():
                by[t] += rows
        if not by:
            continue
        lines += [
            f'\n### {s}\n',
            '| Type | asked | answered | intended | **differ** | ms, half within (old → new) | 95 % within | own memory, most MB | all memory, most MB | files |',
            '| --- | --: | --: | --: | --: | --: | --: | --: | --: | --: |',
        ]
        for t, rows in sorted(by.items()):
            done, differ = sum(r[0] == 'done' for r in rows), sum(r[1] and not r[2] for r in rows)
            meant.update(r[2] for r in rows if r[2])
            total, bad = total + len(rows), bad + differ
            col = lambda i: [r[i] for r in rows]
            two = lambda f, i, form: ' → '.join(format(f(col(j)), form) for j in (i, i + 4))
            high = lambda v: sorted(v)[int(len(v) * 0.95)]
            least = 1 if t.endswith(')') else LEAST  # (the kept and the locked ones are few)
            if done < least and t not in (
                'invalid',
                'invalid (kept)',
                'meta',
                'prepare',
                'nothing kept',
                'no connection',
            ):
                failed.append(f'{s}, {t}: only {done} answers, which proves nothing')
            lines.append(
                f'| {t} | {len(rows)} | {done} | {sum(bool(r[2]) for r in rows)} | {f"**{differ}**" if differ else 0} '
                f'| {two(statistics.median, 3, ".1f")} | {two(high, 3, ".1f")} | {two(max, 4, ".0f")} | {two(max, 5, ".0f")} | {two(sum, 6, "d")} |'
            )
    if bad:
        failed.insert(0, f'{bad} of {total} answers differ')
    head = [
        f'## {"Not the same" if failed else "The same answers"}: {args.title}',
        '',
        f'{total} questions, each asked of both.',
    ]
    head += [f'- **{f}**' for f in failed]
    for what, (x, y) in sorted({(p['set'].split('-')[0], tuple(p['programs'])) for p in parts}):
        same = ': **the very same file, so nothing is compared but that file with itself**' if x == y else ''
        head.append(f'- {what}: program {x} (old) and {y} (new){same}')
    head += [f'- {n} differ as intended ({why}): {INTENDED[why][1]}' for why, n in meant.items()]
    texts = [f.read_text() for f in sorted(Path(args.results).rglob('*.differences.txt'))]
    some = [e for t in texts for e in t.split('\n\n')[:3] if e.strip()][:12]
    tail = (
        ['\n### Some of the differences (all in the files of the run)\n', '```', *(e[:1800] for e in some), '```']
        if some
        else []
    )
    Path(args.out).write_text('\n'.join(head + lines + tail) + '\n')
    print('\n'.join(head + lines + tail))
    sys.exit(bool(failed))


# ---------------------------------------------------------------- programs and data


def sh(*cmd, **kw):
    print('+', *cmd, file=sys.stderr, flush=True)
    return subprocess.run([str(c) for c in cmd], check=True, **kw)


def build(args):
    """The two programs of the source in `args.source`: as in a release, but without its names for debugging."""
    rust, out = Path(args.source) / 'engine/rust', Path(args.out)
    if not (rust / 'crates/client').is_dir():
        sys.exit(f'{args.source}: no engine for the apps in it (engine/rust/crates/client)')
    for file, was, now, what in FAULTS if args.fault else []:
        text, n = re.subn(was, now, (rust / file).read_text(encoding='utf-8'))
        if n != 1:
            sys.exit(f'the fault does not fit any more: {file}: {was} ({n} times)')
        (rust / file).write_text(text, encoding='utf-8')
        print('a fault put in:', what)
    # An engine that leaves large questions to the server says nothing to compare: without that limit both answer them (#860).
    lib_rs = rust / 'crates/client/src/lib.rs'
    text, n = re.subn(
        r'(const WAYS_AT_MOST: usize = )300_000;', r'\g<1>usize::MAX;', lib_rs.read_text(encoding='utf-8')
    )
    if not n and not re.search(r'const WAYS_AT_MOST: usize = .*usize::MAX', text):
        sys.exit('the limit of ways is written in another way now: crates/client/src/lib.rs')
    lib_rs.write_text(text, encoding='utf-8')
    # (a folder of its own, whatever CARGO_TARGET_DIR says: checkouts that share one get each other's crates)
    target = (rust / 'target').resolve()
    env = {**os.environ, 'CARGO_PROFILE_RELEASE_DEBUG': '0', 'CARGO_TARGET_DIR': str(target)}
    sh('cargo', 'build', '--release', '--locked', '-p', 'kante-client', '-p', 'kante-server', cwd=rust, env=env)
    out.mkdir(parents=True, exist_ok=True)
    lib = next(
        target / 'release' / f'libkante_client.{x}'
        for x in ('so', 'dylib')
        if (target / 'release' / f'libkante_client.{x}').exists()
    )
    shutil.copy2(lib, out / 'libkante_client.so')
    shutil.copy2(target / 'release/kante', out / 'kante')


def fetch(url, tries=6):
    """The engine's entrance may take long to let one in."""
    for n in range(tries):
        try:
            with urllib.request.urlopen(url, timeout=120) as r:
                return r.read()
        except OSError as e:
            print(f'{url.rsplit("/", 1)[-1]}: {e}', file=sys.stderr)
            time.sleep(5 * n)
    sys.exit(f'{url} does not come')


OSM = (  # the map of Switzerland: its usual place, then a mirror
    'https://download.geofabrik.de/europe/switzerland-latest.osm.pbf',
    'https://download.openstreetmap.fr/extracts/europe/switzerland-latest.osm.pbf',
)


def raw_data(raw):
    """The public sources that a release is made from (engine/scripts/fetch-data.sh), but for the countries around and the pictures."""
    env = {**os.environ, 'KANTE_RAW': str(raw), 'KANTE_BIN': '/none', 'KANTE_OCCUPANCY': str(raw.parent / 'occupancy')}
    map_ = raw / 'osm/switzerland-latest.osm.pbf'
    map_.parent.mkdir(parents=True, exist_ok=True)
    for url in OSM * 3:
        if not map_.exists():
            r = subprocess.run(['curl', '-fsSL', '--connect-timeout', '20', '--retry', '2', '-o', f'{map_}.part', url])
            if r.returncode == 0:
                Path(f'{map_}.part').rename(map_)
                print('the map is from', url.split('/')[2])
    script = ROOT / 'engine/scripts/fetch-data.sh'
    sh('bash', script, env=env)
    sh('bash', script, '--elevation', env=env)


def is_stale(program, server):
    """Whether this program cannot read what another one built."""
    r = subprocess.run([str(program / 'kante'), 'features', '--data', str(server)], capture_output=True, text=True)
    return r.returncode != 0 or 'was written as' in r.stderr or 'unavailable' in r.stderr


def is_other_format(program, files):
    """Whether its apps want other files than these: then it says so itself."""
    with tempfile.TemporaryDirectory() as folder:
        c = Client(program.resolve() / 'libkante_client.so', files, folder, None, None)
        said = c.ask('Reverse', pb.ReverseRequest(pos=pb.Coord(lat_e7=469490000, lon_e7=74390000)).SerializeToString())
        c.close()
    return said.kind != 'done'


def server_data(program, server, raw):
    server.mkdir(parents=True, exist_ok=True)
    if not (server / 'raw').exists():
        (server / 'raw').symlink_to(raw.resolve())
    sh(program / 'kante', 'build', '--data', server)
    (server / 'raw').unlink()
    if not (server / 'stations3d').exists():
        shutil.copytree(ROOT / 'data/stations3d', server / 'stations3d')


def client_files(program, server, files):
    sh(program / 'kante', 'client', '--data', server, '--out', files)
    (server / 'client').mkdir(exist_ok=True)
    shutil.copy2(files / 'release.json', server / 'client')  # (with it the server gives out live data)


def live_files(program, server, siri, clock, live):
    s = Server(program / 'kante', server, clock, siri, live.parent / 'live.log')
    live.mkdir(parents=True, exist_ok=True)
    (live / 'now').write_bytes(fetch(f'{s.url}/live/now'))
    s.close()


def data(args):
    """What is asked about: a release made from public sources, once, and kept. Then what a program needs in a form of its own."""
    out, own = Path(args.out), Path(args.own)
    programs = {'old': Path(args.old), 'new': Path(args.new)}
    raw = Path(args.raw).resolve()  # (the script that fetches it works from another folder)

    def make(where):
        raw_data(raw)
        server_data(programs['old'], where / 'server', raw)
        client_files(programs['old'], where / 'server', where / 'client')
        release = json.loads((where / 'client/release.json').read_text())
        day = dt.date.today() + dt.timedelta(days=14)
        day += dt.timedelta(days=(1 - day.weekday()) % 7)  # a Tuesday
        about = {**{k: release[k] for k in ('release', 'feed', 'from', 'to')}, 'day': str(day), 'clock': unix(day, 9)}
        s = Server(programs['old'] / 'kante', where / 'server', about['clock'], None, where / 'server.log')
        siri = where / 'made-up.siri.xml'
        env = {**os.environ, 'DAY': str(day), 'NOW': str(about['clock'] - 20)}
        sh('node', ROOT / 'engine/client/delays.mjs', s.url, siri, env=env)
        s.close()
        live_files(programs['old'], where / 'server', siri, about['clock'], where / 'live')
        (where / 'about.json').write_text(json.dumps(about, indent=1))

    if not (out / 'about.json').exists():
        make(out)
    if any(is_stale(p, out / 'server') for p in programs.values()) and not (own / 'about.json').exists():
        print('another form of the data: all of it is made anew, for both from the same sources')
        make(own)
    here = own if (own / 'about.json').exists() else out
    about = json.loads((here / 'about.json').read_text())
    for side, program in programs.items():
        server = here / 'server'
        if is_stale(program, server):
            server = own / f'server-{side}'
            if not server.exists():
                server_data(program, server, raw)
        files = own / f'client-{side}'
        if (server != here / 'server' or is_other_format(program, here / 'client')) and not files.exists():
            print(f'{side}: files of its own form')
            client_files(program, server, files)
            live_files(program, server, here / 'made-up.siri.xml', about['clock'], own / f'live-{side}')


def commits(args):
    """All of it here: two commits, one after the other."""
    work, out = Path(args.work), Path(args.out)
    for side, commit in (('old', args.old), ('new', args.new)):
        source, to = work / f'source-{side}', work / 'programs' / side
        full = subprocess.run(
            ['git', 'rev-parse', commit], cwd=ROOT, check=True, capture_output=True, text=True
        ).stdout.strip()
        if (to / 'commit').exists() and (to / 'commit').read_text() == f'{full} {args.fault and side == "new"}':
            continue
        subprocess.run(['git', 'worktree', 'remove', '--force', str(source)], cwd=ROOT, capture_output=True)
        sh('git', 'worktree', 'add', '--detach', source.resolve(), full, cwd=ROOT)
        build(argparse.Namespace(source=source, out=to, fault=args.fault and side == 'new'))
        (to / 'commit').write_text(f'{full} {args.fault and side == "new"}')
        sh('git', 'worktree', 'remove', '--force', source.resolve(), cwd=ROOT)
    old, new = work / 'programs/old', work / 'programs/new'
    data(argparse.Namespace(old=old, new=new, out=args.data, own=work / 'own', raw=Path(args.data).parent / 'raw'))
    if out.exists() and any(out.iterdir()):
        sys.exit(f'{out} is not empty')
    for s in SETS:
        run(argparse.Namespace(old=old, new=new, data=args.data, own=work / 'own', out=out, set=s, part=0, seed=args.seed, questions=args.questions, minutes=args.minutes))  # fmt: skip
    report(argparse.Namespace(results=out, parts=len(SETS), title=f'{args.old} and {args.new}', out=out / 'report.md'))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(required=True)

    def command(f, *args, **more):
        c = sub.add_parser(f.__name__)
        c.set_defaults(f=f)
        for a in args:
            c.add_argument(
                a if a in ('old', 'new') and f is commits else f'--{a}',
                **({} if a in ('old', 'new') and f is commits else {'required': True}),
            )
        for name, default in more.items():
            kind = {'action': 'store_true'} if default is False else {'type': type(default), 'default': default}
            c.add_argument(f'--{name}', **kind)

    command(
        commits,
        'old',
        'new',
        'data',
        work='/tmp/same-answers',
        out='/tmp/same-answers/results',
        seed=1,
        questions=300,
        minutes=10.0,
        fault=False,
    )
    command(build, 'source', 'out', fault=False)
    command(data, 'old', 'new', 'out', 'own', 'raw')
    command(run, 'old', 'new', 'data', 'own', 'out', 'set', part=0, seed=1, questions=1500, minutes=8.0)
    command(report, 'results', 'out', parts=1, title='')
    args = p.parse_args()
    args.f(args)


if __name__ == '__main__':
    main()
