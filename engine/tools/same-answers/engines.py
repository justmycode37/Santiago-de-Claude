"""An engine of one commit, asked as its askers ask it: the client library through the C interface of the apps
(engine/rust/crates/client/src/ffi.rs), each in a process of its own, and the server over HTTP. Nothing here knows how
either works inside."""

import contextlib, ctypes, os, pickle, socket, struct, subprocess, sys, threading, time
from pathlib import Path
from typing import NamedTuple

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from kante_client import CODES, Engine, KanteError  # noqa: E402

LIBFAKETIME = '/usr/lib/x86_64-linux-gnu/faketime/libfaketime.so.1'
THREADS = 4  # as on a phone


class Said(NamedTuple):
    kind: str  # done, refused, none (cannot be answered now), servers (only the server can), broke
    data: bytes = b''
    code: str = ''
    live: bool = False
    ms: float = 0.0
    rss_mb: float = 0.0
    own_mb: float = 0.0  # the process's own memory, without the files that the system reads as they are needed
    files: int = 0


def clock_env(clock):
    """The same moment for everybody, standing still: what is said of now is then the same too."""
    if clock is None or not os.path.exists(LIBFAKETIME):
        return {}
    at = time.strftime('%Y-%m-%d %H:%M:%S', time.gmtime(clock))
    return {'LD_PRELOAD': LIBFAKETIME, 'FAKETIME': at, 'FAKETIME_DONT_FAKE_MONOTONIC': '1', 'TZ': 'UTC'}


class Peak:
    """The most memory a process had while it was asked, looked at every few ms."""

    def __init__(self, pid):
        self.file, self.on, self.rss, self.own = f'/proc/{pid}/status', threading.Event(), 0, 0
        if os.path.exists(self.file):
            threading.Thread(target=self.watch, daemon=True).start()

    def look(self):
        with contextlib.suppress(OSError):
            for line in open(self.file, encoding='ascii', errors='replace'):
                if line.startswith('VmRSS:'):
                    self.rss = max(self.rss, int(line.split()[1]))
                elif line.startswith('RssAnon:'):
                    self.own = max(self.own, int(line.split()[1]))
                    return

    def watch(self):
        while self.on.wait():
            self.look()
            time.sleep(0.004)

    def __enter__(self):
        self.rss = self.own = 0
        self.on.set()

    def __exit__(self, *_):
        self.on.clear()
        self.look()

    @property
    def mb(self):
        return self.rss / 1024, self.own / 1024


# ---------------------------------------------------------------- the client library, in its own process

(WAIT, MORE, GET, DROP, NOTE, ROOM, SAID, SAID_NO, NOT_NOW, SERVERS, STATE, TIDY, LOG, ENDED) = range(14)


class Task(ctypes.Structure):
    _fields_ = [
        ('kind', ctypes.c_int32),
        ('code', ctypes.c_int32),
        ('id', ctypes.c_uint64),
        ('ms', ctypes.c_int64),
        ('data', ctypes.c_void_p),
        ('len', ctypes.c_size_t),
    ]


class Host:
    """What an app does for the engine: files, room and time. Time is made up: it goes on by a ms a step, and by what `pause` says."""

    def __init__(self, lib, files, folder, live, clock):
        self.files, self.folder, self.live, self.clock = Path(files), str(folder), live and Path(live), clock
        self.now, self.ids, self.kept, self.away, self.fetched, self.logs = 1000, 0, set(), False, 0, []
        self.spent, self.answers = 0.0, {}
        c, p, i64 = ctypes, ctypes.c_void_p, ctypes.c_int64
        self.lib = lib = c.CDLL(str(lib))
        for name, res, *args in (
            ('session_new', p, c.c_char_p, c.c_char_p, c.c_size_t, c.c_size_t, c.c_size_t, i64),
            ('session_free', None, p),
            ('session_front', None, p, c.c_bool, i64),
            ('session_ask', None, p, c.c_uint64, c.c_char_p, c.c_char_p, c.c_size_t, c.c_bool, i64),
            ('session_prepare', None, p, c.c_char_p, c.c_size_t, c.c_bool, i64),
            ('session_room', None, p, c.c_bool, c.c_bool),
            ('session_got', None, p, c.c_uint64, c.c_uint32, c.c_char_p, c.c_size_t, c.c_char_p, i64, i64, i64),
            ('session_next', Task, p, i64),
            ('said', Task, c.c_char_p, c.c_size_t, c.c_char_p, c.c_size_t),
            ('task_free', None, Task),
        ):
            f = getattr(lib, f'kante_{name}')
            f.restype, f.argtypes = res, args
        self.open()

    def open(self):
        self.s = self.lib.kante_session_new(self.folder.encode(), None, 0, THREADS, 0, self.now)
        self.lib.kante_session_front(self.s, True, self.now)
        self.run()

    def timed(self, f, *args):
        t = time.perf_counter()
        try:
            return f(*args)
        finally:
            self.spent += time.perf_counter() - t

    def run(self, till=None):
        """Does what the engine says until it waits, or the answer to `till` is there. False: it has ended."""
        for _ in range(100_000):
            self.now += 1
            t = self.timed(self.lib.kante_session_next, self.s, self.now)
            data = ctypes.string_at(t.data, t.len) if t.len else b''
            kind, code, id_ = t.kind, t.code, t.id
            self.lib.kante_task_free(t)
            if kind == GET:
                self.get(id_, data.decode(), code == 1)
            elif kind == ROOM:
                self.lib.kante_session_room(self.s, True, True)
            elif kind == DROP:
                self.kept.discard(data.decode())
            elif kind == LOG:
                self.logs.append(data.decode())
            elif kind in (SAID, SAID_NO, NOT_NOW, SERVERS):
                self.answers[id_] = (kind, code, data)
            elif kind == ENDED:
                return False
            elif kind == WAIT and (till is None or till in self.answers or t.ms < 0):
                return True
            elif kind == WAIT:
                self.now = max(self.now, t.ms)  # (it waits for a moment)
        raise RuntimeError('the engine never comes to an end')

    def get(self, id_, what, kept_only):
        path, _, etag = what.partition('\n')
        status, data, tag = 404, b'', ''
        if path.startswith('live/'):
            if self.live and etag and path == 'live/now':
                status = 304
            elif self.live and (self.live / path[5:]).is_file():
                status, data, tag = 200, (self.live / path[5:]).read_bytes(), 'made-up'
        elif kept_only and path not in self.kept or self.away and path not in self.kept:
            status = 0
        elif (file := self.files / path.removeprefix('client/')).is_file():
            status, data = 200, file.read_bytes()
            self.fetched += path not in self.kept
            if path.endswith('.bin'):
                self.kept.add(path)
        date = self.clock or 0
        self.timed(
            self.lib.kante_session_got, self.s, id_, status, data, len(data), tag.encode(), date, self.now, self.now
        )

    def ask(self, method, request, mode):
        """`mode`: files (all may be fetched), kept (as it is), away (nothing new can be had)."""
        self.ids += 1
        self.away, self.fetched, self.spent = mode == 'away', 0, 0.0
        if method == 'Said':  # what a journey says by the times this phone knows: no session
            n = struct.unpack('>I', request[:4])[0]
            a, b = request[4 : 4 + n], request[4 + n :]
            t = self.timed(self.lib.kante_said, a, len(a), b, len(b))
            data = ctypes.string_at(t.data, t.len) if t.len else b''
            kind = t.kind
            self.lib.kante_task_free(t)
            return Said('done' if kind == SAID else 'none', data, ms=self.spent * 1e3)
        self.lib.kante_session_ask(
            self.s, self.ids, method.encode(), request, len(request), not self.live or mode == 'away', self.now
        )
        alive = self.run(self.ids)
        said = self.answers.pop(self.ids, None)
        self.answers.clear()
        rest = {'ms': self.spent * 1e3, 'files': self.fetched}
        if not alive or 'It broke' in self.logs:
            self.logs.clear()
            if not alive:
                self.open()
            return Said('broke', **rest)
        if said is None:
            return Said('none', code='no word', **rest)
        kind, code, data = said
        if kind == SAID:
            return Said('done', data, live=code == 1, **rest)
        if kind == SAID_NO:
            return Said('refused', data, CODES[code], **rest)
        return Said('none' if kind == NOT_NOW else 'servers', **rest)

    def pause(self, ms):
        self.now += ms
        if not self.run():
            self.open()

    def prepare(self, request):
        self.lib.kante_session_prepare(self.s, request, len(request), True, self.now)
        self.run()

    def locked(self, request):
        """The phone is locked: held rides alone may still be asked for."""
        self.lib.kante_session_front(self.s, False, self.now)
        self.run()
        said = self.ask('CachedRefresh', request, 'kept')
        self.lib.kante_session_front(self.s, True, self.now)
        self.run()
        return said


def worker():
    """Asked by `Client` through stdin, answers on stdout: pickled, each with its length before it."""
    source, out = sys.stdin.buffer, os.fdopen(os.dup(1), 'wb')
    os.dup2(2, 1)
    host, peak = Host(*pickle.loads(bytes.fromhex(sys.argv[2]))), Peak(os.getpid())
    while head := source.read(4):
        what, *args = pickle.loads(source.read(struct.unpack('>I', head)[0]))
        with peak:
            said = getattr(host, what)(*args)
        if isinstance(said, Said):
            said = said._replace(rss_mb=peak.mb[0], own_mb=peak.mb[1])
        said = pickle.dumps(said)
        out.write(struct.pack('>I', len(said)) + said)
        out.flush()


class Client:
    def __init__(self, lib, files, folder, live, clock):
        self.args, self.env = (str(lib), str(files), str(folder), live and str(live), clock), clock_env(clock)
        Path(folder).mkdir(parents=True, exist_ok=True)
        self.start()

    def start(self):
        cmd = [sys.executable, '-I', __file__, 'worker', pickle.dumps(self.args).hex()]
        env = {**os.environ, **self.env}
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)

    def call(self, *what):
        try:
            what = pickle.dumps(what)
            self.p.stdin.write(struct.pack('>I', len(what)) + what)
            self.p.stdin.flush()
            if len(head := self.p.stdout.read(4)) == 4:
                return pickle.loads(self.p.stdout.read(struct.unpack('>I', head)[0]))
        except BrokenPipeError:
            pass
        self.start()  # (its whole process ended)
        return Said('broke', code=f'exit {self.p.poll()}')

    def ask(self, method, request, mode='files'):
        return self.call('ask', method, request, mode)

    def close(self):
        self.p.stdin.close()
        self.p.wait(20)


# ---------------------------------------------------------------- the server


class Raw:
    """Bytes in the place of a message, for kante_client.Engine."""

    def __init__(self, data):
        self.data = data

    def SerializeToString(self):
        return self.data

    FromString = staticmethod(bytes)


class Server:
    def __init__(self, program, data, clock, siri=None, log=None):
        with socket.socket() as s:
            s.bind(('127.0.0.1', 0))
            port = s.getsockname()[1]
        # (NO_FAKE_STAT: the files keep their own times, by which the server knows that they are as they were built)
        env = {**os.environ, **clock_env(clock), 'NO_FAKE_STAT': '1', 'KANTE_WARM_STATIONS': '0'}
        if siri:
            env['KANTE_RT_FILE'] = str(siri)
        cmd = [program, 'serve', '--data', data, '--port', port, '--bind', '127.0.0.1', '--app', '/nowhere']
        self.log = open(log or os.devnull, 'ab')
        self.p = subprocess.Popen([str(x) for x in cmd], env=env, stdout=self.log, stderr=self.log)
        self.url = f'http://127.0.0.1:{port}'
        self.engine, self.peak = Engine(self.url, timeout=120), Peak(self.p.pid)
        for _ in range(1200):
            if self.p.poll() is not None:
                raise RuntimeError(f'the server ended ({self.p.returncode}), see {log}')
            with contextlib.suppress(KanteError):
                if not siri or self.engine.ask('GetMeta', {}).get('realtime', {}).get('trips'):
                    self.engine.ask('GetMeta', {})
                    break
            time.sleep(0.25)
        else:
            raise RuntimeError(f'the server does not answer, see {log}')
        # It also runs without the files that `kante build` made, only with other answers: that would prove little.
        without = [x.strip() for x in Path(log).read_text().splitlines() if 'was changed since' in x] if log else []
        if without:
            self.close()
            raise RuntimeError('the server does not use its files: ' + '; '.join(without))

    def ask(self, method, request, mode='files'):
        said, t = None, time.perf_counter()
        with self.peak:
            try:
                data = self.engine._first(self.engine._call(method, Raw(request), Raw), method)
                said = Said('done', data)
            except KanteError as e:
                said = Said('broke' if self.p.poll() is not None else 'refused', e.message.encode(), e.code)
        rss, own = self.peak.mb
        return said._replace(ms=(time.perf_counter() - t) * 1e3, rss_mb=rss, own_mb=own)

    def close(self):
        self.p.kill()
        self.p.wait(20)


if __name__ == '__main__' and sys.argv[1:2] == ['worker']:
    worker()
