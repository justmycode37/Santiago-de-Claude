#!/usr/bin/env python3
"""Tests fetch/inspire_ad_wfs.py against a mock INSPIRE AD WFS: tiling/splitting, street-id prefix splitting,
resuming after failure, and total-count verification (preserving existing output on mismatch).

    python3 -I scripts/test_inspire_ad_wfs.py
"""
import http.server, os, re, shutil, subprocess, sys, tempfile, threading, unittest, urllib.parse, zipfile

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fetch", "inspire_ad_wfs.py")
# 4x4 km area in 2 km tiles: SW has 25 (>20 -> 4x 1 km tiles, 1 empty), NW 0, E 3; Address_E sits on 3 tile edges
ADDRESSES = (
    [(f"Address_D{i}", 100 + i * 50, 100 + i * 50) for i in range(12)]
    + [(f"Address_F{i}", 1100 + i * 50, 1100 + i * 50) for i in range(12)]
    + [("Address_E", 2000, 1000), ("Address_S1", 2500, 600), ("Address_S2", 3500, 1500)]
)
ADMIN = ["03", "031", "03101", "03159", "03101000", "03159034"]
# 32 streets under "03" (>20 -> split by digit) plus non-matching prefixes (other state, no leading 0, letter, no digit)
TWICE = "ThoroughfareName_031000"
STREETS = [f"ThoroughfareName_03{d}{i:03d}" for d in "1234" for i in range(8)] + [
    "ThoroughfareName_0435301101923", "ThoroughfareName_31550116354009001", "ThoroughfareName_03K18", "ThoroughfareName_X1",
]
member = lambda kind, i, extra="": f'<wfs:member><{kind} gml:id="{i}">{extra}</{kind}></wfs:member>'
bbox = lambda x, y, s: f"{x},{y},{x + s},{y + s},urn:ogc:def:crs:EPSG::25832"
address_requests = lambda: [b for t, b, hits in Wfs.seen if t == "ad:Address" and not hits]


def collection(members, hits):
    head = (
        '<?xml version="1.0"?><wfs:FeatureCollection xmlns:wfs="http://www.opengis.net/wfs/2.0" '
        f'xmlns:gml="http://www.opengis.net/gml/3.2" numberMatched="{len(members)}" numberReturned="{0 if hits else len(members)}">'
    )
    return (head + ("" if hits else "".join(members)) + "</wfs:FeatureCollection>").encode()


class Wfs(http.server.BaseHTTPRequestHandler):
    seen, fail_after, extra_address, streets, max_filter = [], None, False, STREETS, None

    def log_message(self, *_):
        pass

    def do_GET(self):
        q = {k: v[0] for k, v in urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query).items()}
        t, hits = q["TYPENAMES"], q.get("RESULTTYPE") == "hits"
        Wfs.seen.append((t, q.get("BBOX", ""), hits))
        if Wfs.max_filter is not None and len(q.get("FILTER", "")) > Wfs.max_filter:
            self.send_response(400); self.end_headers(); return
        if t == "ad:Address":
            pts = ADDRESSES + ([("Address_X", 5000, 5000)] if Wfs.extra_address else [])
            if "BBOX" in q:
                x0, y0, x1, y1 = (float(v) for v in q["BBOX"].split(",")[:4])
                pts = [p for p in pts if x0 <= p[1] <= x1 and y0 <= p[2] <= y1]
            if not hits and Wfs.fail_after is not None:
                if Wfs.fail_after == 0:
                    self.send_response(503); self.end_headers(); return
                Wfs.fail_after -= 1
            members = [member("Address", i, f"<gml:pos>{x} {y}</gml:pos>") for i, x, y in pts]
        elif t == "ad:ThoroughfareName":
            f = q.get("FILTER", "")
            lits = re.findall(r"<fes:Literal>([^*<]*)\*</fes:Literal>", f)
            inc, exc = ((lits[0], lits[1:]) if "<fes:And>" in f else ("", lits)) if "<fes:Not>" in f else (lits[0] if lits else "", [])
            members = [member("ThoroughfareName", s) for s in Wfs.streets if s.startswith(inc) and not any(s.startswith(e) for e in exc)]
            if any(f'"{TWICE}"' in m for m in members):  # duplicate member by xlink:href, counted by service
                members.append(f'<wfs:member xlink:href="https://registry.example/id/{TWICE}"/>')
        else:
            members = [member("AdminUnitName", f"AdminUnitName_{a}") for a in ADMIN]
        body = collection(members, hits)
        self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)


class Test(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Wfs)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.url = f"http://127.0.0.1:{cls.server.server_address[1]}/wfs"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def setUp(self):
        Wfs.seen, Wfs.fail_after, Wfs.extra_address, Wfs.streets, Wfs.max_filter = [], None, False, STREETS, None
        self.dir = tempfile.mkdtemp()
        self.out = os.path.join(self.dir, "ni.zip")
        self.addCleanup(shutil.rmtree, self.dir)

    def run_script(self):
        return subprocess.run(
            [sys.executable, "-I", SCRIPT, "ni", self.out, "--url", self.url, "--area", "0,0,4000,4000",
             "--tile-m", "2000", "--split-above", "20", "--pause", "0", "--retry-pause", "0"],
            capture_output=True, text=True,
        )

    def zip_ids(self, prefix=""):
        with zipfile.ZipFile(self.out) as z:
            names = [n for n in z.namelist() if n.startswith(prefix)]
            return z.namelist(), set(re.findall(r'gml:id="([^"]+)"', b"".join(z.read(n) for n in names).decode()))

    def test_tiles_streets_and_the_total(self):
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        names, got = self.zip_ids()
        self.assertEqual(got, {i for i, _, _ in ADDRESSES} | {f"AdminUnitName_{a}" for a in ADMIN} | set(STREETS))
        self.assertEqual(sorted(names), sorted([
            "admin.gml", "streets-031.gml", "streets-032.gml", "streets-033.gml", "streets-034.gml",
            "streets-03-rest.gml", "streets-04.gml", "streets-3.gml", "streets-all-rest.gml",
            "addresses-0-0-1000.gml", "addresses-1000-0-1000.gml", "addresses-1000-1000-1000.gml", "addresses-2000-0-2000.gml",
        ]))
        self.assertEqual(sorted(address_requests()), sorted([bbox(0, 0, 1000), bbox(1000, 0, 1000), bbox(1000, 1000, 1000), bbox(2000, 0, 2000)]))
        self.assertFalse(os.path.exists(self.out + ".parts"))

    def test_no_long_filter_where_no_id_goes_on_without_a_digit(self):
        # Gateway refuses 10-term NOT filters: skip them when the 10 digit counts sum to the parent count
        Wfs.streets = [s for s in STREETS if s not in ("ThoroughfareName_03K18", "ThoroughfareName_X1")]
        Wfs.max_filter = 1500
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.zip_ids("streets-")[1], set(Wfs.streets))
        Wfs.streets = STREETS
        os.remove(self.out)
        shutil.rmtree(self.out + ".parts", ignore_errors=True)
        r = self.run_script()
        self.assertEqual(r.returncode, 1)
        self.assertIn("go on with no digit", r.stderr)
        self.assertFalse(os.path.exists(self.out))

    def test_a_stopped_run_goes_on_where_it_stopped(self):
        Wfs.fail_after = 2
        r = self.run_script()
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertIn("the pieces are kept for the next run", r.stderr)
        self.assertFalse(os.path.exists(self.out))
        first = address_requests()
        self.assertEqual(len(first), 2 + 4, first)  # 2 answered, then 4 tries of the 3rd
        Wfs.seen, Wfs.fail_after = [], None
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(sorted(address_requests()), sorted(first[2:3] + [bbox(2000, 0, 2000)]))
        self.assertFalse([1 for t, _, hits in Wfs.seen if t != "ad:Address" and not hits], "names asked for again")

    def test_a_total_that_does_not_match_keeps_the_file_there(self):
        with open(self.out, "wb") as f:
            f.write(b"old")
        Wfs.extra_address = True
        r = self.run_script()
        self.assertEqual(r.returncode, 1)
        self.assertIn("ad:Address 27 of 28", r.stderr)
        with open(self.out, "rb") as f:
            self.assertEqual(f.read(), b"old")
        self.assertTrue(os.path.isdir(self.out + ".parts"))


if __name__ == "__main__":
    unittest.main()
