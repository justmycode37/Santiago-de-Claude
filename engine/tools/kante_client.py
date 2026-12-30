"""Kante evaluation client. Queries run through the Rust WebAssembly program in engine/client/program."""

import base64, json, re, struct, subprocess, sys, threading, time, urllib.error, urllib.request, weakref
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "pb"))
from google.protobuf import json_format  # noqa: E402
from google.protobuf.message import DecodeError  # noqa: E402
from kante.v1 import engine_pb2 as pb  # noqa: E402

__all__ = [
    "Engine",
    "KanteError",
    "pb",
    "coord",
    "latlon",
    "decode_path",
    "encode_path",
    "HOP_PRECISION",
    "word",
    "to_json",
    "as_dict",
    "message",
    "lonlat",
    "flat_walk",
]
AGENT, SERVICE, HOP_PRECISION = "santiago-de-claude-tools/1.0", pb.DESCRIPTOR.services_by_name["Engine"], 5
LOCAL = pb.DESCRIPTOR.services_by_name["LocalEngine"]
REMOTE = frozenset(("GetMeta", "GetFormation"))
METHODS = {**LOCAL.methods_by_name, **{name: SERVICE.methods_by_name[name] for name in REMOTE}}
PIPE = Path(__file__).resolve().parents[1] / "client" / "pipe.mjs"
CODES = (
    "OK CANCELLED UNKNOWN INVALID_ARGUMENT DEADLINE_EXCEEDED NOT_FOUND ALREADY_EXISTS PERMISSION_DENIED RESOURCE_EXHAUSTED "
    "FAILED_PRECONDITION ABORTED OUT_OF_RANGE UNIMPLEMENTED INTERNAL UNAVAILABLE DATA_LOSS UNAUTHENTICATED"
).split()
PATHS = {
    "Trip": {"geometry": 7, "path": 7},
    "RideLeg": {"geometry": 7, "path": 7},
    "Walk": {"geometry": 7},
    "HopWay": {"path": HOP_PRECISION},
}
OLD_WORDS = {("Mode", "ON_DEMAND"): "ondemand", ("DoorKind", "ADDRESS"): "addr"}


class KanteError(Exception):
    def __init__(self, code, message=""):
        super().__init__(f"{code}: {message}" if message else code)
        self.code, self.message = code, message


coord = lambda lat, lon: pb.Coord(lat_e7=round(lat * 1e7), lon_e7=round(lon * 1e7))
latlon = lambda c: (c.lat_e7 / 1e7, c.lon_e7 / 1e7)
_snake = lambda name: re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()
word = lambda enum, value: _word(enum.DESCRIPTOR, value) if value else ""
to_json = lambda msg, **kw: json_format.MessageToJson(msg, ensure_ascii=False, **kw)
lonlat = lambda cs: [
    [c["lon"], c["lat"]]
    if isinstance(c, dict)
    else list(c)
    if isinstance(c, (list, tuple))
    else list(reversed(latlon(c)))
    for c in cs
]
message = lambda cls, body: json_format.ParseDict(_numbers(cls.DESCRIPTOR, body), cls())
_value = lambda f, x: (
    as_dict(x) if f.message_type is not None else _word(f.enum_type, x) if f.enum_type is not None else x
)
_trailers = lambda body: {
    k.strip().lower(): v.strip()
    for l in body.decode("utf-8", "replace").split("\r\n")
    if ":" in l
    for k, v in (l.split(":", 1),)
}


def decode_path(s, precision=7):
    out, i, lat, lon, f = [], 0, 0, 0, 10**precision
    while i < len(s):
        d = []
        for _ in range(2):
            r = sh = 0
            while i < len(s):
                b, i = ord(s[i]) - 63, i + 1
                r, sh = r | ((b & 0x1F) << sh), sh + 5
                if b < 0x20:
                    break
            d.append(~(r >> 1) if r & 1 else r >> 1)
        lat, lon = lat + d[0], lon + d[1]
        out.append([lon / f, lat / f])
    return out


def encode_path(points, precision=7):
    out, plat, plon, f = [], 0, 0, 10**precision
    for lon, lat in points:
        la, lo = round(lat * f), round(lon * f)
        for v in (la - plat, lo - plon):
            v = ~(v << 1) if v < 0 else v << 1
            while v >= 0x20:
                out.append(chr((0x20 | (v & 0x1F)) + 63))
                v >>= 5
            out.append(chr(v + 63))
        plat, plon = la, lo
    return "".join(out)


def _word(desc, value):
    if value == 0 or (v := desc.values_by_number.get(value)) is None:
        return "" if value == 0 else value
    name = v.name.removeprefix(_snake(desc.name).upper() + "_")
    return OLD_WORDS.get((desc.name, name), name.lower().replace("_and_", "+").replace("_", "-"))


def _number(desc, w):
    if isinstance(w, int) or w in ("", None):
        return w if isinstance(w, int) else 0
    if (
        n := next((v.number for v in desc.values if v.name == w or (v.number and _word(desc, v.number) == w)), None)
    ) is not None:
        return n
    raise ValueError(f"{desc.name}: no value {w!r}")


def _present(m, f):
    try:
        return m.HasField(f.name)
    except ValueError:
        return True


def as_dict(msg):
    d = msg.DESCRIPTOR
    if d.name == "Coord":
        return dict(zip(("lat", "lon"), latlon(msg)))
    if d.name == "Leg":
        return {"type": c, **as_dict(getattr(msg, c))} if (c := msg.WhichOneof("kind")) else {}
    out, paths = {}, PATHS.get(d.name, {})
    for f in d.fields:
        if f.is_repeated if hasattr(f, "is_repeated") else f.label == f.LABEL_REPEATED:
            out[f.json_name] = [_value(f, x) for x in getattr(msg, f.name)]
        elif f.name in paths:
            if _present(msg, f):
                out[f.json_name] = [
                    {"lat": lat, "lon": lon} for lon, lat in decode_path(getattr(msg, f.name), paths[f.name])
                ]
        elif _present(msg, f) and (f.message_type is None or msg.HasField(f.name)):
            out[f.json_name] = _value(f, getattr(msg, f.name))
    return out


def _numbers(desc, body):
    if desc.name == "Coord" and ("lat" in body or "lon" in body):
        return {"latE7": round(body.get("lat", 0) * 1e7), "lonE7": round(body.get("lon", 0) * 1e7)}
    out, paths = {}, PATHS.get(desc.name, {})
    for k, v in body.items():
        if (f := desc.fields_by_name.get(k) or next((x for x in desc.fields if x.json_name == k), None)) is None:
            raise ValueError(f"{desc.name}: no field {k!r}")
        if f.name in paths and isinstance(v, list):
            out[k] = encode_path(lonlat(v), paths[f.name])
            continue
        one = lambda x: (
            _numbers(f.message_type, x)
            if f.message_type and isinstance(x, dict)
            else _number(f.enum_type, x)
            if f.enum_type
            else x
        )
        out[k] = [one(x) for x in v] if isinstance(v, list) else one(v)
    return out


def flat_walk(w):
    if "geometry" in w:
        w["geometry"] = lonlat(w["geometry"])
    for k in ("door", "startDoor"):
        if w.get(k) and "pos" in w[k]:
            pos = (door := dict(w[k])).pop("pos")
            w[k] = {**door, "lat": pos["lat"], "lon": pos["lon"]}
    return w


def _frames(read):
    while head := read(5):
        if len(head) < 5 or len(body := read(n) if (n := struct.unpack(">BI", head)[1]) else b"") < n:
            raise KanteError("DATA_LOSS", "a cut-off frame")
        yield head[0], body


def _code(code):
    if isinstance(code, int) and 0 <= code < len(CODES):
        return CODES[code]
    if isinstance(code, str) and code in CODES:
        return code
    if isinstance(code, str) and code.isdigit() and len(code) <= 2:
        return _code(int(code))
    return "UNKNOWN"


def _status(fields):
    if (code := fields.get("grpc-status")) in (None, "0"):
        return None
    return KanteError(_code(code), urllib.request.unquote(fields.get("grpc-message", "")))


class Engine:
    """One local session per source. The optional WASM and live inputs follow engine/client/local.mjs."""

    _methods = {_snake(m.name): m for m in METHODS.values()}

    def __init__(self, base="http://127.0.0.1:8080", timeout=60, agent=AGENT):
        self.source = str(base)
        self.base, self.timeout, self.agent = self.source.split(",", 1)[0].rstrip("/"), timeout, agent
        self._lock = threading.Lock()
        self._worker = None

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    @staticmethod
    def _stop(worker):
        # EOF lets pipe.mjs free its Rust session. Bound shutdown even if WASM is stuck.
        try:
            try:
                worker.stdin.close()
            except BrokenPipeError:
                pass
            worker.wait(timeout=1)
        except subprocess.TimeoutExpired:
            worker.kill()
            worker.wait()
        finally:
            worker.stdout.close()

    def _release(self):
        if self._worker is not None:
            self._worker = None
            self._cleanup()

    def close(self):
        with self._lock:
            self._release()

    def _local(self, method, body, timeout):
        # Measure queued time too. A timed-out waiter must never kill another caller's request.
        deadline = time.monotonic() + timeout
        if timeout <= 0 or not self._lock.acquire(timeout=timeout):
            raise KanteError("DEADLINE_EXCEEDED", "Local engine busy")
        try:
            if self._worker is None or self._worker.poll() is not None:
                self._release()
                try:
                    self._worker = subprocess.Popen(
                        ["node", str(PIPE), self.source], stdin=subprocess.PIPE, stdout=subprocess.PIPE
                    )
                except OSError as exc:
                    raise KanteError("UNAVAILABLE", "Node is required to run the local engine") from exc
                self._cleanup = weakref.finalize(self, Engine._stop, self._worker)
            worker = self._worker
            timer = threading.Timer(deadline - time.monotonic(), worker.kill)
            timer.start()
            try:
                worker.stdin.write((json.dumps([method, base64.b64encode(body).decode()]) + "\n").encode())
                worker.stdin.flush()
                line = worker.stdout.readline()
                if not line:
                    raise EOFError()
                data, code, detail = json.loads(line)
                if data is not None:
                    return base64.b64decode(data, validate=True)
            except (OSError, EOFError) as exc:
                expired = time.monotonic() >= deadline
                self._release()
                if expired:
                    raise KanteError("DEADLINE_EXCEEDED", "Local engine timed out") from exc
                raise KanteError("UNAVAILABLE", "Local engine exited") from exc
            except (ValueError, TypeError) as exc:
                self._release()
                raise KanteError("DATA_LOSS", "Invalid local reply") from exc
            except BaseException:
                # Interrupting an in-flight request leaves its answer unread. Never reuse the pipe.
                self._release()
                raise
            finally:
                timer.cancel()
                timer.join()
            raise KanteError(_code(code) if code else "UNAVAILABLE", detail or "No local answer")
        finally:
            self._lock.release()

    def __getattr__(self, name):
        if (m := self._methods.get(name)) is None:
            raise AttributeError(name)
        req_cls = getattr(pb, m.input_type.name)

        def call(request=None, **fields):
            return self.call(m.name, request if request is not None else req_cls(**fields))

        return call

    def ask(self, method, body, timeout=None):
        m = METHODS.get(method)
        if m is None:
            raise KanteError("UNIMPLEMENTED", method)
        return as_dict(self.call(method, message(getattr(pb, m.input_type.name), body), timeout))

    def call(self, method, request, timeout=None):
        m = METHODS.get(method)
        if m is None:
            raise KanteError("UNIMPLEMENTED", method)
        if getattr(request, "DESCRIPTOR", None) is not m.input_type:
            raise KanteError("INVALID_ARGUMENT", f"{method} requires {m.input_type.name}")
        timeout = self.timeout if timeout is None else timeout
        body = request.SerializeToString()
        response_class = getattr(pb, m.output_type.name)
        try:
            if method in LOCAL.methods_by_name:
                return response_class.FromString(self._local(method, body, timeout))
            return self._remote(method, body, response_class, timeout)
        except DecodeError as exc:
            raise KanteError("DATA_LOSS", "Invalid protobuf reply") from exc

    def _remote(self, method, body, response_class, timeout):
        if method not in REMOTE:
            raise KanteError("UNIMPLEMENTED", method)
        if not self.base.startswith(("http://", "https://")):
            raise KanteError("UNAVAILABLE", f"{method} requires an HTTP origin")
        hdrs = {
            "Content-Type": "application/grpc-web+proto",
            "X-Grpc-Web": "1",
            "Accept": "application/grpc-web+proto",
            "User-Agent": self.agent,
        }
        http = urllib.request.Request(
            f"{self.base}/kante.v1.Engine/{method}", struct.pack(">BI", 0, len(body)) + body, hdrs
        )
        try:
            with urllib.request.urlopen(http, timeout=timeout) as response:
                return self._answer(response, response_class)
        except urllib.error.HTTPError as e:
            with e:
                raise _status({k.lower(): v for k, v in e.headers.items()}) or KanteError(
                    "UNAVAILABLE", f"HTTP {e.code}"
                ) from None
        except (urllib.error.URLError, OSError) as e:
            raise KanteError("UNAVAILABLE", str(getattr(e, "reason", e))) from None

    @staticmethod
    def _answer(r, response_class):
        headers = {k.lower(): v for k, v in r.headers.items()}
        if "grpc-status" in headers:
            raise _status(headers) or KanteError("DATA_LOSS", "Missing result")
        answer = None
        for flag, data in _frames(r.read):
            if flag == 0x80:
                trailers = _trailers(data)
                if "grpc-status" not in trailers:
                    raise KanteError("DATA_LOSS", "Missing final status")
                if err := _status(trailers):
                    raise err
                if answer is None or r.read(1):
                    raise KanteError("DATA_LOSS", "Expected one unary reply")
                return response_class.FromString(answer)
            if flag != 0 or answer is not None:
                raise KanteError("DATA_LOSS", "Invalid unary frame")
            answer = data
        raise KanteError("UNAVAILABLE", "The answer ended without its status")
