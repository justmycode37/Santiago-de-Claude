"""gRPC-Web client for Kante (kante/proto/kante/v1/engine.proto). Needs stdlib + google.protobuf."""
import re, struct, sys, urllib.error, urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "pb"))
from google.protobuf import json_format  # noqa: E402
from kante.v1 import engine_pb2 as pb  # noqa: E402

__all__ = ["Engine", "KanteError", "pb", "coord", "latlon", "decode_path", "encode_path", "HOP_PRECISION", "word", "to_json",
           "as_dict", "message", "lonlat", "flat_walk"]

AGENT = "santiago-de-claude-tools/1.0"
SERVICE = pb.DESCRIPTOR.services_by_name["Engine"]
CODES = ["OK", "CANCELLED", "UNKNOWN", "INVALID_ARGUMENT", "DEADLINE_EXCEEDED", "NOT_FOUND", "ALREADY_EXISTS",
         "PERMISSION_DENIED", "RESOURCE_EXHAUSTED", "FAILED_PRECONDITION", "ABORTED", "OUT_OF_RANGE", "UNIMPLEMENTED",
         "INTERNAL", "UNAVAILABLE", "DATA_LOSS", "UNAUTHENTICATED"]
HOP_PRECISION = 5
PATHS = {"Trip": {"geometry": 7, "path": 7}, "RideLeg": {"geometry": 7, "path": 7}, "Walk": {"geometry": 7}, "HopWay": {"path": HOP_PRECISION}}
OLD_WORDS = {("Mode", "ON_DEMAND"): "ondemand", ("DoorKind", "ADDRESS"): "addr"}


class KanteError(Exception):
    def __init__(self, code, message=""):
        super().__init__(f"{code}: {message}" if message else code)
        self.code, self.message = code, message


def coord(lat, lon):
    return pb.Coord(lat_e7=round(lat * 1e7), lon_e7=round(lon * 1e7))


def latlon(c):
    return c.lat_e7 / 1e7, c.lon_e7 / 1e7


def decode_path(s, precision=7):
    out, i, lat, lon, f = [], 0, 0, 0, 10 ** precision
    while i < len(s):
        delta = []
        for _ in range(2):
            r = shift = 0
            while i < len(s):
                b = ord(s[i]) - 63
                i += 1
                r |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20:
                    break
            delta.append(~(r >> 1) if r & 1 else r >> 1)
        lat, lon = lat + delta[0], lon + delta[1]
        out.append([lon / f, lat / f])
    return out


def encode_path(points, precision=7):
    out, plat, plon, f = [], 0, 0, 10 ** precision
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


def word(enum, value):
    return _word(enum.DESCRIPTOR, value) if value else ""


def _word(enum_desc, value):
    v = enum_desc.values_by_number.get(value)
    if v is None or value == 0:
        return "" if value == 0 else value
    prefix = re.sub(r"(?<!^)(?=[A-Z])", "_", enum_desc.name).upper() + "_"
    name = v.name[len(prefix):] if v.name.startswith(prefix) else v.name
    return OLD_WORDS.get((enum_desc.name, name), name.lower().replace("_and_", "+").replace("_", "-"))


def _number(enum_desc, w):
    if isinstance(w, int):
        return w
    if w in ("", None):
        return 0
    for v in enum_desc.values:
        if v.name == w or (v.number and _word(enum_desc, v.number) == w):
            return v.number
    raise ValueError(f"{enum_desc.name}: no value {w!r}")


def _present(m, f):
    try:
        return m.HasField(f.name)
    except ValueError:
        return True


def _value(f, x):
    return as_dict(x) if f.message_type is not None else _word(f.enum_type, x) if f.enum_type is not None else x


def as_dict(msg):
    d = msg.DESCRIPTOR
    if d.name == "Coord":
        lat, lon = latlon(msg)
        return {"lat": lat, "lon": lon}
    if d.name == "Leg":
        case = msg.WhichOneof("kind")
        return {"type": case, **as_dict(getattr(msg, case))} if case else {}
    out = {}
    for f in d.fields:
        if f.is_repeated if hasattr(f, "is_repeated") else f.label == f.LABEL_REPEATED:
            out[f.json_name] = [_value(f, x) for x in getattr(msg, f.name)]
        elif f.name in PATHS.get(d.name, {}):
            if _present(msg, f):
                out[f.json_name] = [{"lat": lat, "lon": lon} for lon, lat in decode_path(getattr(msg, f.name), PATHS[d.name][f.name])]
        elif _present(msg, f) and (f.message_type is None or msg.HasField(f.name)):
            out[f.json_name] = _value(f, getattr(msg, f.name))
    return out


def message(cls, body):
    return json_format.ParseDict(_numbers(cls.DESCRIPTOR, body), cls())


def _numbers(desc, body):
    if desc.name == "Coord" and ("lat" in body or "lon" in body):
        return {"latE7": round(body.get("lat", 0) * 1e7), "lonE7": round(body.get("lon", 0) * 1e7)}
    out = {}
    for k, v in body.items():
        f = desc.fields_by_name.get(k) or next((x for x in desc.fields if x.json_name == k), None)
        if f is None:
            raise ValueError(f"{desc.name}: no field {k!r}")
        if f.name in PATHS.get(desc.name, {}) and isinstance(v, list):
            out[k] = encode_path(lonlat(v), PATHS[desc.name][f.name])
            continue
        one = (lambda x: _numbers(f.message_type, x) if f.message_type is not None and isinstance(x, dict)
               else _number(f.enum_type, x) if f.enum_type is not None else x)
        out[k] = [one(x) for x in v] if isinstance(v, list) else one(v)
    return out


def lonlat(coords):
    return [[c["lon"], c["lat"]] if isinstance(c, dict) else list(c) if isinstance(c, (list, tuple))
            else list(reversed(latlon(c))) for c in coords]


def flat_walk(w):
    if "geometry" in w:
        w["geometry"] = lonlat(w["geometry"])
    for k in ("door", "startDoor"):
        if w.get(k) and "pos" in w[k]:
            door = dict(w[k])
            pos = door.pop("pos")
            w[k] = {**door, "lat": pos["lat"], "lon": pos["lon"]}
    return w


def to_json(msg, **kw):
    return json_format.MessageToJson(msg, ensure_ascii=False, **kw)


def _snake(name):
    return re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()


def _frames(read):
    while head := read(5):
        if len(head) < 5:
            raise KanteError("DATA_LOSS", "a cut-off frame")
        flag, n = struct.unpack(">BI", head)
        body = read(n) if n else b""
        if len(body) < n:
            raise KanteError("DATA_LOSS", "a cut-off frame")
        yield flag, body


def _trailers(body):
    out = {}
    for line in body.decode("utf-8", "replace").split("\r\n"):
        if ":" in line:
            k, v = line.split(":", 1)
            out[k.strip().lower()] = v.strip()
    return out


def _status(fields):
    code = fields.get("grpc-status")
    if code is None or code == "0":
        return None
    name = CODES[int(code)] if code.isdigit() and int(code) < len(CODES) else "UNKNOWN"
    return KanteError(name, urllib.request.unquote(fields.get("grpc-message", "")))


class Engine:
    def __init__(self, base="http://127.0.0.1:8080", timeout=60, agent=AGENT):
        self.base, self.timeout, self.agent = base.rstrip("/"), timeout, agent
        self._methods = {_snake(m.name): m for m in SERVICE.methods}

    def __getattr__(self, name):
        method = self.__dict__.get("_methods", {}).get(name)
        if method is None:
            raise AttributeError(name)
        req_cls, res_cls = getattr(pb, method.input_type.name), getattr(pb, method.output_type.name)
        streaming = method.server_streaming if hasattr(method, "server_streaming") else name.startswith("stream_")

        def call(request=None, **fields):
            req = request if request is not None else req_cls(**fields)
            answers = self._call(method.name, req, res_cls)
            if streaming:
                return answers
            return self._first(answers, method.name)
        return call

    @staticmethod
    def _first(answers, method):
        out = None
        for a in answers:
            if out is None:
                out = a
        if out is None:
            raise KanteError("INTERNAL", f"{method}: no answer")
        return out

    def ask(self, method, body, timeout=None):
        m = SERVICE.methods_by_name[method]
        req = message(getattr(pb, m.input_type.name), body)
        return as_dict(self._first(self._call(m.name, req, getattr(pb, m.output_type.name), timeout), method))

    def _call(self, method, req, response_class, timeout=None):
        body = req.SerializeToString()
        http = urllib.request.Request(f"{self.base}/kante.v1.Engine/{method}", struct.pack(">BI", 0, len(body)) + body, {
            "Content-Type": "application/grpc-web+proto", "X-Grpc-Web": "1",
            "Accept": "application/grpc-web+proto", "User-Agent": self.agent})
        try:
            r = urllib.request.urlopen(http, timeout=timeout or self.timeout)
        except urllib.error.HTTPError as e:
            raise _status({k.lower(): v for k, v in e.headers.items()}) or KanteError("UNAVAILABLE", f"HTTP {e.code}") from None
        except (urllib.error.URLError, OSError) as e:
            raise KanteError("UNAVAILABLE", str(getattr(e, "reason", e))) from None
        return self._answers(r, response_class)

    @staticmethod
    def _answers(r, response_class):
        with r:
            headers = {k.lower(): v for k, v in r.headers.items()}
            if "grpc-status" in headers:
                if err := _status(headers):
                    raise err
                return
            ended = False
            for flag, data in _frames(r.read):
                if flag & 1:
                    raise KanteError("INTERNAL", "a compressed frame (none was asked for)")
                if flag & 0x80:
                    if err := _status(_trailers(data)):
                        raise err
                    ended = True
                    break
                yield response_class.FromString(data)
            if not ended:
                raise KanteError("UNAVAILABLE", "the answer ended without its status")
