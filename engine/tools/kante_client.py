"""gRPC-Web client for Kante (engine/proto/kante/v1/engine.proto). Needs stdlib + google.protobuf."""

import re, struct, sys, urllib.error, urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "pb"))
from google.protobuf import json_format  # noqa: E402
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


def _status(fields):
    if (code := fields.get("grpc-status")) in (None, "0"):
        return None
    name = CODES[int(code)] if code.isdigit() and int(code) < len(CODES) else "UNKNOWN"
    return KanteError(name, urllib.request.unquote(fields.get("grpc-message", "")))


class Engine:
    def __init__(self, base="http://127.0.0.1:8080", timeout=60, agent=AGENT):
        self.base, self.timeout, self.agent = base.rstrip("/"), timeout, agent
        self._methods = {_snake(m.name): m for m in SERVICE.methods}

    def __getattr__(self, name):
        if (m := self.__dict__.get("_methods", {}).get(name)) is None:
            raise AttributeError(name)
        req_cls, res_cls = getattr(pb, m.input_type.name), getattr(pb, m.output_type.name)
        streaming = m.server_streaming if hasattr(m, "server_streaming") else name.startswith("stream_")

        def call(request=None, **fields):
            ans = self._call(m.name, request if request is not None else req_cls(**fields), res_cls)
            return ans if streaming else self._first(ans, m.name)

        return call

    @staticmethod
    def _first(answers, method):
        if not (ans := list(answers)):
            raise KanteError("INTERNAL", f"{method}: no answer")
        return ans[0]

    def ask(self, method, body, timeout=None):
        m = SERVICE.methods_by_name[method]
        return as_dict(
            self._first(
                self._call(
                    m.name, message(getattr(pb, m.input_type.name), body), getattr(pb, m.output_type.name), timeout
                ),
                method,
            )
        )

    def _call(self, method, req, response_class, timeout=None):
        body = req.SerializeToString()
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
            r = urllib.request.urlopen(http, timeout=timeout or self.timeout)
        except urllib.error.HTTPError as e:
            raise _status({k.lower(): v for k, v in e.headers.items()}) or KanteError(
                "UNAVAILABLE", f"HTTP {e.code}"
            ) from None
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
            for flag, data in _frames(r.read):
                if flag & 1:
                    raise KanteError("INTERNAL", "a compressed frame (none was asked for)")
                if flag & 0x80:
                    if err := _status(_trailers(data)):
                        raise err
                    return
                yield response_class.FromString(data)
            raise KanteError("UNAVAILABLE", "the answer ended without its status")
