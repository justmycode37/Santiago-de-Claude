"""The Python client (kante_client.py) offline: positions and paths as the API has them (the paths decoded as
src/polyline.ts decodes them, one cut short too), the dict view both ways, gRPC-Web answers as frames and as a
trailers-only answer, and forecast_error's reading of a trip saved from the old JSON API. Run by CI's `schema` job
(.github/workflows/engine.yml) on Debian's protobuf and the newest; exit code 1 on any failure.

    python3 -I kante/tools/test_kante_client.py
"""
import io
import json
import struct
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE / "accuracy"))
import google.protobuf  # noqa: E402
import kante_client as K  # noqa: E402
from kante_client import pb  # noqa: E402
import forecast_error as FE  # noqa: E402

failed = 0


def check(ok, what):
    global failed
    failed += not ok
    print(("  ok    " if ok else "  FAIL  ") + what)


print(f"kante_client on protobuf {google.protobuf.__version__}")

# paths: Google's own example at precision 5, the API's precision 7 anywhere on earth
check(K.encode_path([[-120.2, 38.5], [-120.95, 40.7], [-126.453, 43.252]], 5) == "_p~iF~ps|U_ulLnnqC_mqNvxq`@", "Google's example at precision 5")
pts = [[7.4391285, 46.9488311], [7.4402065, 46.9481075], [-122.4194155, 37.7749295], [179.9999999, -89.9999999]]
check(K.decode_path(K.encode_path(pts)) == pts, "precision 7 round trip, worldwide")
# one cut short gives what src/polyline.ts's decodePath() gives (node: decodePath(encodePath(pts.slice(0, 2)).slice(0, n)))
s = K.encode_path(pts[:2])
for cut, ts in [(17, [[7.4391285, 46.9488311], [7.4391313, 46.9481075]]), (15, [[7.4391285, 46.9488311], [7.4391285, 46.9481075]]),
                (9, [[0.0007925, 46.9488311]]), (5, [[0, 1.6503479]]), (1, [[0, 7e-7]])]:
    got = K.decode_path(s[:cut])
    check(len(got) == len(ts) and all(abs(a - b) < 1e-9 for p, q in zip(got, ts) for a, b in zip(p, q)), f"cut to {cut} characters: {got}, as decodePath()")

# positions
c = K.coord(46.9488311, 7.4391285)
check((c.lat_e7, c.lon_e7) == (469488311, 74391285) and K.latlon(c) == (46.9488311, 7.4391285), "coord() and latlon()")

# the dict view
w = pb.Walk(geometry=K.encode_path(pts[:2]), door=pb.WalkDoor(pos=c, kind=pb.DOOR_KIND_ADDRESS))
d = K.as_dict(w)
check(d["geometry"] == [{"lat": 46.9488311, "lon": 7.4391285}, {"lat": 46.9481075, "lon": 7.4402065}], "a path as positions in degrees")
f = K.flat_walk(json.loads(json.dumps(d)))
check(f["geometry"] == pts[:2] and "pos" not in f["door"] and f["door"]["lat"] == 46.9488311 and f["door"]["kind"] == "addr",
      f"flat_walk(): a door's position as lat/lon, its kind as the JSON API's word: {f['door']}")
check(K.word(pb.PlaceKind, pb.PLACE_KIND_ADDRESS) == "address" and K.word(pb.Mode, pb.MODE_ON_DEMAND) == "ondemand", "enums as the JSON API's words")
check(K.message(pb.Walk, d) == w, "message() of the dict view is the message")
r = K.message(pb.PlanRequest, {"from": {"pos": {"lat": 46.9488311, "lon": 7.4391285}}, "to": {"id": "st:1"}, "options": {"stairs": ""}})
check(getattr(r, "from").pos.lat_e7 == 469488311, "a request's position in degrees")
check(K.as_dict(pb.HopWay(path="_p~iF~ps|U"))["path"] == [{"lat": 38.5, "lon": -120.2}], "a hop's way at precision 5")
check("path" not in K.as_dict(pb.HopWay()), "a hop without a way has no path (not an empty one)")
check(K.as_dict(pb.HopWay(path=""))["path"] == [], "a hop's way sent empty is an empty path")


# gRPC-Web answers
class Answer(io.BytesIO):
    def __init__(self, body, headers):
        super().__init__(body)
        self.headers = headers


def frame(flag, body):
    return struct.pack(">BI", flag, len(body)) + body


check(list(K.Engine._answers(Answer(b"", {"grpc-status": "0"}), pb.VehiclesResponse)) == [], "trailers-only OK: no answers, no error")
try:
    list(K.Engine._answers(Answer(b"", {"Grpc-Status": "5", "grpc-message": "no%20such"}), pb.Trip))
    check(False, "a trailers-only error is raised")
except K.KanteError as e:
    check(e.code == "NOT_FOUND" and e.message == "no such", "a trailers-only error is raised")
body = frame(0, pb.Meta(valid_to="x").SerializeToString()) + frame(0x80, b"grpc-status: 0\r\n")
check([a.valid_to for a in K.Engine._answers(Answer(body, {}), pb.Meta)] == ["x"], "a message, then the trailers")
try:
    list(K.Engine._answers(Answer(frame(1, b""), {}), pb.Meta))
    check(False, "a compressed frame is refused")
except K.KanteError as e:
    check(e.code == "INTERNAL", "a compressed frame is refused")

# a trip saved from the old JSON API
t = FE.from_old_api({"tripId": "t", "serviceDate": "d", "line": {}, "liveInfo": {"state": "timetable"}, "calls": [{"seq": 1, "arr": 10, "live": False}]})
check(t.line.mode == 0 and t.calls[0].aimed_arr == 10, "forecast_error: an old trip without a mode")

print(f"\n{'all ok' if not failed else f'{failed} failed'}")
sys.exit(1 if failed else 0)
