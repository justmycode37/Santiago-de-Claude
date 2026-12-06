"""The Kante engine's API for the Python scripts: its calls (kante/proto/kante/v1/engine.proto) over gRPC-Web, with
the messages generated from the schema (kante/tools/pb, `npm run proto`). Needs only the standard library and
`google.protobuf` (3.20 or later; Debian's python3-protobuf).

    import sys; from pathlib import Path
    sys.path.insert(0, str(Path(__file__).resolve().parents[N] / "kante" / "tools"))   # (works under python3 -I too)
    from kante_client import Engine, pb

    kante = Engine("http://127.0.0.1:8080")
    res = kante.plan(pb.PlanRequest(to=pb.PlaceRef(id="st:8507000"), ...))     # or the fields: kante.plan(to={...})
    for d in kante.due(station="8507000", after=900).due: ...

Each call is the method's name in snake case (GetTrip: get_trip, PlanWalk: plan_walk) and answers its response
message; a stream (StreamVehicles) is a generator of them. An answer other than OK raises KanteError, with the gRPC
status (`code`, as its name: "INVALID_ARGUMENT") and the engine's message.

Scripts that keep and compare answers as JSON use the dict view instead: `kante.ask("PlanWalk", body)` takes the
request as a dict and answers one (as_dict(): the fields by their JSON names, enums as words, a Leg as its ride or
walk with `type`, a position as {"lat", "lon"} in degrees, a path as a list of them), and `message()` makes a message
of such a dict.

On the wire a position (Coord) is in 10⁷ of a degree (coord() makes one, latlon() reads one) and a path is an encoded
polyline (decode_path(), encode_path()).
"""
import re
import struct
import sys
import urllib.error
import urllib.request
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


class KanteError(Exception):
    """The engine said no (code: the gRPC status by its name), or could not be reached ("UNAVAILABLE")."""

    def __init__(self, code, message=""):
        super().__init__(f"{code}: {message}" if message else code)
        self.code, self.message = code, message


def coord(lat, lon):
    """A point (Coord) from its latitude and longitude, in degrees."""
    return pb.Coord(lat_e7=round(lat * 1e7), lon_e7=round(lon * 1e7))


def latlon(c):
    """A Coord's (lat, lon) in degrees."""
    return c.lat_e7 / 1e7, c.lon_e7 / 1e7


# A path's precision (kante/proto's conventions): 7, except a vehicle's way between two stops (HopWay.path).
HOP_PRECISION = 5
# The string fields that are paths, by message, with their precision.
PATHS = {"Trip": {"geometry": 7, "path": 7}, "RideLeg": {"geometry": 7, "path": 7}, "Walk": {"geometry": 7},
         "HopWay": {"path": HOP_PRECISION}}


def decode_path(s, precision=7):
    """An encoded polyline (a path of the API) as its points, [[lon, lat], …] in degrees. One cut short gives what
    src/polyline.ts's decodePath() gives: a number it ends in is as far as it goes, one missing is 0."""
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
    """Points ([[lon, lat], …] in degrees) as an encoded polyline."""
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


# (where the JSON API's word was not the enum's name)
OLD_WORDS = {("Mode", "ON_DEMAND"): "ondemand", ("DoorKind", "ADDRESS"): "addr"}


def word(enum, value):
    """An enum's value as the word the engine's JSON API had for it: Mode.MODE_BUS → "bus", WalkStepKind
    STAIRS_UP → "stairs-up", ObservedKind ARR_AND_DEP → "arr+dep"; "" for UNSPECIFIED. enum: the generated
    enum wrapper (pb.Mode)."""
    return _word(enum.DESCRIPTOR, value) if value else ""


def _word(enum_desc, value):
    v = enum_desc.values_by_number.get(value)
    if v is None or value == 0:
        return "" if value == 0 else value
    prefix = re.sub(r"(?<!^)(?=[A-Z])", "_", enum_desc.name).upper() + "_"
    name = v.name[len(prefix):] if v.name.startswith(prefix) else v.name
    return OLD_WORDS.get((enum_desc.name, name), name.lower().replace("_and_", "+").replace("_", "-"))


def _number(enum_desc, w):
    """An enum's number from its word ("" for UNSPECIFIED, as word() gives it), its full name or its number."""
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
    except ValueError:  # a field without presence: always there
        return True


def as_dict(msg):
    """A message as a dict: each field by its JSON name (camelCase), with its default where it has no presence (an
    optional or message field left out is left out); enums as the engine's words (word()); a Leg, which is only a
    choice of ride or walk, as the one chosen with "type": "ride" or "walk"."""
    d = msg.DESCRIPTOR
    if d.name == "Coord":
        lat, lon = latlon(msg)
        return {"lat": lat, "lon": lon}
    if d.name == "Leg":
        case = msg.WhichOneof("kind")
        return {"type": case, **as_dict(getattr(msg, case))} if case else {}
    out = {}
    for f in d.fields:
        # (protobuf 7 has only is_repeated; 3.x/4.x only label)
        if (f.is_repeated if hasattr(f, "is_repeated") else f.label == f.LABEL_REPEATED):
            out[f.json_name] = [_value(f, x) for x in getattr(msg, f.name)]
        elif f.name in PATHS.get(d.name, {}):
            if _present(msg, f):  # (HopWay's is optional: absent where only the straight line is known)
                out[f.json_name] = [{"lat": lat, "lon": lon} for lon, lat in decode_path(getattr(msg, f.name), PATHS[d.name][f.name])]
        elif _present(msg, f) and (f.message_type is None or msg.HasField(f.name)):
            out[f.json_name] = _value(f, getattr(msg, f.name))
    return out


def _value(f, x):
    if f.message_type is not None:
        return as_dict(x)
    if f.enum_type is not None:
        return _word(f.enum_type, x)
    return x


def message(cls, body):
    """A message of class `cls` (pb.PlanRequest) from a dict: fields by their JSON or proto names, enums by word,
    name or number (as_dict()'s form)."""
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
    """A line (the dict view's positions, Coord messages, or [lon, lat] pairs) as [[lon, lat], …], as the engine's
    tools read lines."""
    return [[c["lon"], c["lat"]] if isinstance(c, dict) else list(c) if isinstance(c, (list, tuple))
            else list(reversed(latlon(c))) for c in coords]


def flat_walk(w):
    """A walk of the dict view as the line tools (compare.rs, the renderers) read one: its geometry [[lon, lat], …],
    each door's lat and lon beside its kind (as the JSON API had them). Changes `w` and answers it."""
    if "geometry" in w:
        w["geometry"] = lonlat(w["geometry"])
    for k in ("door", "startDoor"):
        if w.get(k) and "pos" in w[k]:
            door = dict(w[k])
            pos = door.pop("pos")
            w[k] = {**door, "lat": pos["lat"], "lon": pos["lon"]}
    return w


def to_json(msg, **kw):
    """A message as protobuf's JSON (camelCase fields, enums by name), for printing or keeping."""
    return json_format.MessageToJson(msg, ensure_ascii=False, **kw)


def _snake(name):
    return re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()


def _frames(read):
    """The gRPC-Web frames of an answer: (flag, bytes), read as they come."""
    while True:
        head = read(5)
        if not head:
            return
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
    """KanteError for a status other than OK in these headers or trailers; None for OK or none given."""
    code = fields.get("grpc-status")
    if code is None or code == "0":
        return None
    name = CODES[int(code)] if code.isdigit() and int(code) < len(CODES) else "UNKNOWN"
    return KanteError(name, urllib.request.unquote(fields.get("grpc-message", "")))


class Engine:
    """The engine at `base` (its origin: http://127.0.0.1:8080). timeout: seconds for each call."""

    def __init__(self, base="http://127.0.0.1:8080", timeout=60, agent=AGENT):
        self.base, self.timeout, self.agent = base.rstrip("/"), timeout, agent
        self._methods = {_snake(m.name): m for m in SERVICE.methods}

    def __getattr__(self, name):
        method = self.__dict__.get("_methods", {}).get(name)
        if method is None:
            raise AttributeError(name)
        request_class = getattr(pb, method.input_type.name)
        response_class = getattr(pb, method.output_type.name)
        streaming = method.server_streaming if hasattr(method, "server_streaming") else name.startswith("stream_")

        def call(request=None, **fields):
            req = request if request is not None else request_class(**fields)
            answers = self._call(method.name, req, response_class)
            if streaming:
                return answers
            out = None
            for a in answers:
                if out is None:
                    out = a
            if out is None:
                raise KanteError("INTERNAL", f"{method.name}: no answer")
            return out

        return call

    def ask(self, method, body, timeout=None):
        """A unary call in the dict view: `method` by its name ("PlanWalk"), the request and the answer as dicts
        (message(), as_dict()); timeout: seconds, for this call. Raises KanteError as the calls do."""
        m = SERVICE.methods_by_name[method]
        req = message(getattr(pb, m.input_type.name), body)
        out = None
        for a in self._call(m.name, req, getattr(pb, m.output_type.name), timeout):
            if out is None:
                out = a
        if out is None:
            raise KanteError("INTERNAL", f"{method}: no answer")
        return as_dict(out)

    def _call(self, method, req, response_class, timeout=None):
        body = req.SerializeToString()
        http = urllib.request.Request(f"{self.base}/kante.v1.Engine/{method}", struct.pack(">BI", 0, len(body)) + body, {
            "Content-Type": "application/grpc-web+proto", "X-Grpc-Web": "1", "Accept": "application/grpc-web+proto",
            "User-Agent": self.agent})
        try:
            r = urllib.request.urlopen(http, timeout=timeout or self.timeout)
        except urllib.error.HTTPError as e:
            raise _status(dict((k.lower(), v) for k, v in e.headers.items())) or KanteError("UNAVAILABLE", f"HTTP {e.code}") from None
        except (urllib.error.URLError, OSError) as e:
            raise KanteError("UNAVAILABLE", str(getattr(e, "reason", e))) from None
        return self._answers(r, response_class)

    @staticmethod
    def _answers(r, response_class):
        with r:
            # a trailers-only answer (an error at once, or a stream with nothing in it) has its status in the headers
            headers = dict((k.lower(), v) for k, v in r.headers.items())
            if "grpc-status" in headers:
                err = _status(headers)
                if err:
                    raise err
                return
            ended = False
            for flag, data in _frames(r.read):
                if flag & 1:
                    raise KanteError("INTERNAL", "a compressed frame (none was asked for)")
                if flag & 0x80:
                    err = _status(_trailers(data))
                    if err:
                        raise err
                    ended = True
                    break
                yield response_class.FromString(data)
            if not ended:
                raise KanteError("UNAVAILABLE", "the answer ended without its status")
