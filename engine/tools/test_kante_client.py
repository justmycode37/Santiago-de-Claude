"""Offline tests for kante_client.py and forecast_error.py: python3 -I engine/tools/test_kante_client.py"""

import base64, io, json, os, struct, sys, tempfile
from unittest.mock import patch
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE / "accuracy")]
import forecast_error as FE, google.protobuf, kante_client as K  # noqa: E402
from kante_client import pb  # noqa: E402

failed = 0


def check(ok, what):
    global failed
    failed += not ok
    print(("  ok    " if ok else "  FAIL  ") + what)


class Answer(io.BytesIO):
    def __init__(self, body, headers):
        super().__init__(body)
        self.headers = headers


frame = lambda flag, body: struct.pack(">BI", flag, len(body)) + body


def check_err(body, headers, cls, code, what, msg=None):
    try:
        K.Engine._answer(Answer(body, headers), cls)
        check(False, what)
    except K.KanteError as e:
        check(e.code == code and (msg is None or e.message == msg), what)


print(f"kante_client on protobuf {google.protobuf.__version__}")
pts = [[7.4391285, 46.9488311], [7.4402065, 46.9481075], [-122.4194155, 37.7749295], [179.9999999, -89.9999999]]
s, c = K.encode_path(pts[:2]), K.coord(46.9488311, 7.4391285)
w = pb.Walk(geometry=s, door=pb.WalkDoor(pos=c, kind=pb.DOOR_KIND_ADDRESS))
d = K.as_dict(w)
f = K.flat_walk(json.loads(json.dumps(d)))
r = K.message(
    pb.PlanRequest,
    {"from": {"pos": {"lat": 46.9488311, "lon": 7.4391285}}, "to": {"id": "st:1"}, "options": {"stairs": ""}},
)
body = frame(0, pb.Meta(valid_to="x").SerializeToString()) + frame(0x80, b"grpc-status: 0\r\n")
t = FE.from_old_api(
    {
        "tripId": "t",
        "serviceDate": "d",
        "line": {},
        "liveInfo": {"state": "timetable"},
        "calls": [{"seq": 1, "arr": 10, "live": False}],
    }
)
for ok, what in (
    (
        K.encode_path([[-120.2, 38.5], [-120.95, 40.7], [-126.453, 43.252]], 5) == "_p~iF~ps|U_ulLnnqC_mqNvxq`@",
        "Google's example at precision 5",
    ),
    (K.decode_path(K.encode_path(pts)) == pts, "precision 7 round trip, worldwide"),
    *(
        (
            len(g := K.decode_path(s[:cut])) == len(ts)
            and all(abs(a - b) < 1e-9 for p, q in zip(g, ts) for a, b in zip(p, q)),
            f"cut to {cut} characters: {g}, as decodePath()",
        )
        for cut, ts in (
            (17, [[7.4391285, 46.9488311], [7.4391313, 46.9481075]]),
            (15, [[7.4391285, 46.9488311], [7.4391285, 46.9481075]]),
            (9, [[0.0007925, 46.9488311]]),
            (5, [[0, 1.6503479]]),
            (1, [[0, 7e-7]]),
        )
    ),
    ((c.lat_e7, c.lon_e7) == (469488311, 74391285) and K.latlon(c) == (46.9488311, 7.4391285), "coord() and latlon()"),
    (
        d["geometry"] == [{"lat": 46.9488311, "lon": 7.4391285}, {"lat": 46.9481075, "lon": 7.4402065}],
        "a path as positions in degrees",
    ),
    (
        f["geometry"] == pts[:2]
        and "pos" not in f["door"]
        and f["door"]["lat"] == 46.9488311
        and f["door"]["kind"] == "addr",
        f"flat_walk(): a door's position as lat/lon, its kind as the JSON API's word: {f['door']}",
    ),
    (
        K.word(pb.PlaceKind, pb.PLACE_KIND_ADDRESS) == "address" and K.word(pb.Mode, pb.MODE_ON_DEMAND) == "ondemand",
        "enums as the JSON API's words",
    ),
    (K.message(pb.Walk, d) == w, "message() of the dict view is the message"),
    (getattr(r, "from").pos.lat_e7 == 469488311, "a request's position in degrees"),
    (K.as_dict(pb.HopWay(path="_p~iF~ps|U"))["path"] == [{"lat": 38.5, "lon": -120.2}], "a hop's way at precision 5"),
    ("path" not in K.as_dict(pb.HopWay()), "a hop without a way has no path (not an empty one)"),
    (K.as_dict(pb.HopWay(path=""))["path"] == [], "a hop's way sent empty is an empty path"),
    (K.Engine._answer(Answer(body, {}), pb.Meta).valid_to == "x", "a message, then the trailers"),
    (t.line.mode == 0 and t.calls[0].aimed_arr == 10, "forecast_error: an old trip without a mode"),
):
    check(ok, what)
check_err(
    b"",
    {"Grpc-Status": "5", "grpc-message": "no%20such"},
    pb.Trip,
    "NOT_FOUND",
    "a trailers-only error is raised",
    "no such",
)
check_err(frame(1, b""), {}, pb.Meta, "DATA_LOSS", "a compressed frame is refused")
check_err(b"", {"grpc-status": "0"}, pb.Meta, "DATA_LOSS", "a unary request requires a message")
check_err(frame(0, b"") + body, {}, pb.Meta, "DATA_LOSS", "a duplicate unary result is rejected")
check_err(body + frame(0, b""), {}, pb.Meta, "DATA_LOSS", "a message after the trailers is rejected")
check_err(frame(0, b"") + frame(128, b"grpc-status: 5"), {}, pb.Meta, "NOT_FOUND", "final errors win")


def expect_error(code, call):
    try:
        call()
    except K.KanteError as e:
        check(e.code == code, f"expected {code}, got {e.code}")
    else:
        check(False, f"missing {code}")


# Run the real Node pipe and local session adapter with a fixture in place of the generated WASM
# bindings. The schema check runs before WASM is built. Fail on any Python or Node HTTP attempt.
with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    (folder / "package.json").write_text('{"type":"module"}')
    (folder / "kante_client_bg.wasm").touch()
    (folder / "kante_client.js").write_text(r"""
import { appendFileSync, existsSync } from 'node:fs';
const record = (row) => appendFileSync(new URL('./calls', import.meta.url), JSON.stringify(row) + '\n');
export default () => ({ memory: { buffer: new Uint8Array() } });
export class Session {
    front() { this.reply = { kind: existsSync(new URL('./fail', import.meta.url)) ? 'closed' : 'open' }; }
    ask(id, method, bytes, alone) {
        const body = Buffer.from(bytes);
        record([method, body.toString('base64'), alone]);
        const status = body.subarray(2).toString();
        if (status === 'timeout') return;
        if (status === 'exit') process.exit(1);
        this.reply = ['NotFound', 'InvalidArgument', 'OutOfRange'].includes(status)
            ? { id, kind: 'refused', code: status, text: 'fixture' }
            : status === 'none' ? { id, kind: 'none' }
            : { id, kind: 'done', live: !existsSync(new URL('./offline', import.meta.url)), data: status === 'bad' ? Uint8Array.of(255) : new Uint8Array() };
    }
    next() {
        const task = this.reply ?? { kind: 'wait' };
        this.reply = null;
        return { ...task, free() {} };
    }
    free() { record('closed'); }
}
""")
    guard = folder / "no-http.mjs"
    guard.write_text("globalThis.fetch = () => process.exit(91);")
    source = f"https://example.invalid,{folder}"
    with (
        patch.dict(os.environ, {"NODE_OPTIONS": f"--import={guard.as_uri()}"}),
        patch("urllib.request.urlopen", side_effect=AssertionError("unexpected HTTP")),
        K.Engine(source, timeout=5) as engine,
    ):
        expected = []
        for method in K.LOCAL.methods:
            request = getattr(pb, method.input_type.name)()
            reply = getattr(engine, K._snake(method.name))(request)
            expected.append([method.name, "", True])
            check(reply.DESCRIPTOR is method.output_type, f"{method.name} uses the local worker")
        engine.ask("Search", {"q": "Bern"})
        query_bytes = pb.SearchRequest(q="Bern").SerializeToString()
        expected.append(["Search", base64.b64encode(query_bytes).decode(), True])
        records = folder / "calls"
        check([json.loads(line) for line in records.read_text().splitlines()] == expected, "method names and requests")
        # The local session cannot serve these two methods without a live overlay.
        (folder / "offline").touch()
        expect_error("UNAVAILABLE", engine.refresh)
        expect_error("UNAVAILABLE", engine.vehicles)
        check(engine.search() == pb.SearchResponse(), "offline search stays local")
        (folder / "offline").unlink()
        for text, code in (
            ("NotFound", "NOT_FOUND"),
            ("InvalidArgument", "INVALID_ARGUMENT"),
            ("OutOfRange", "OUT_OF_RANGE"),
            ("none", "UNAVAILABLE"),
            ("bad", "DATA_LOSS"),
        ):
            expect_error(code, lambda: engine.search(q=text))
        expect_error("UNIMPLEMENTED", lambda: engine.ask("Unknown", {}))
        expect_error("INVALID_ARGUMENT", lambda: engine.get_meta(pb.SearchRequest(q="Bern")))
        worker = engine._worker
        with engine._lock:
            expect_error("DEADLINE_EXCEEDED", lambda: engine.ask("Search", {}, timeout=0.01))
        check(worker.poll() is None, "a queued timeout cannot terminate another request")
        expect_error("DEADLINE_EXCEEDED", lambda: engine.ask("Search", {"q": "timeout"}, timeout=0.2))
        check(worker.poll() is not None and worker.stdout.closed, "deadline reaps the process and closes the pipe")
        expect_error("UNAVAILABLE", lambda: engine.search(q="exit"))
        check(engine._worker is None, "failed session is discarded")
        with patch("subprocess.Popen", side_effect=FileNotFoundError):
            expect_error("UNAVAILABLE", lambda: engine.search(q="missing"))
        (folder / "fail").touch()
        expect_error("UNAVAILABLE", lambda: engine.search(q="missing release"))
        check(engine._worker is None, "failed startup closes the input pipe")
        (folder / "fail").unlink()
        check(engine.search(q="retry") == pb.SearchResponse(), "retry starts a fresh local session")
        worker = engine._worker
    check(worker.poll() == 0 and worker.stdout.closed and records.read_text().endswith('"closed"\n'), "clean shutdown")

with K.Engine("https://example.invalid") as engine, patch("urllib.request.urlopen") as send:
    for method in K.SERVICE.methods:
        send.return_value = Answer(frame(0, b"") + frame(128, b"grpc-status: 0"), {})
        getattr(engine, K._snake(method.name))()
    check(
        sorted(c.args[0].full_url for c in send.call_args_list)
        == ["https://example.invalid/kante.v1.Engine/" + name for name in ("GetFormation", "GetMeta")]
        and engine._worker is None,
        "metadata and coach formations are the only remote methods",
    )
print(f"\n{'all ok' if not failed else f'{failed} failed'}")
sys.exit(1 if failed else 0)
