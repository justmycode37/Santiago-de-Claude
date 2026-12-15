#!/usr/bin/env python3
"""fetch/inspire_ad_wfs.py against a stand-in for an INSPIRE AD WFS without paging: tiles (an empty one skipped, a
full one cut in four, an address on tiles' edges in three pieces and counted once), street names by district, a run
stopped by a failing service and resumed without asking again for what it has, and a total that does not match (the
file there kept).

    python3 -I scripts/test_inspire_ad_wfs.py
"""
import http.server
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.parse
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "fetch", "inspire_ad_wfs.py")

# a 4 x 4 km area in 2 km tiles: the first holds 25 (more than 20: cut in four 1 km tiles, one of them empty), the
# one north of it none, the one east of it 3; Address_E lies on the edges of three of these pieces
ADDRESSES = [(f"Address_D{i}", 100 + i * 50, 100 + i * 50) for i in range(12)]
ADDRESSES += [(f"Address_F{i}", 1100 + i * 50, 1100 + i * 50) for i in range(12)]
ADDRESSES += [("Address_E", 2000, 1000), ("Address_S1", 2500, 600), ("Address_S2", 3500, 1500)]
ADMIN = ["03", "031", "03101", "03159", "03101000", "03159034"]
# 32 street names under "03" (more than 20: split by the next digit), and ids as Lower Saxony has them beside the
# pattern: another state's key, a key without its 0, a letter where a digit goes, an id with no digit at all
STREETS = [f"ThoroughfareName_03{d}{i:03d}" for d in "1234" for i in range(8)]
TWICE = "ThoroughfareName_031000"
STREETS += ["ThoroughfareName_0435301101923", "ThoroughfareName_31550116354009001", "ThoroughfareName_03K18","ThoroughfareName_X1"]


def collection(members, hits):
    head = ('<?xml version="1.0"?><wfs:FeatureCollection xmlns:wfs="http://www.opengis.net/wfs/2.0" '
            f'xmlns:gml="http://www.opengis.net/gml/3.2" numberMatched="{len(members)}" '
            f'numberReturned="{0 if hits else len(members)}">')
    return (head + ("" if hits else "".join(members)) + "</wfs:FeatureCollection>").encode()


def member(kind, i, extra=""):
    return f'<wfs:member><{kind} gml:id="{i}">{extra}</{kind}></wfs:member>'


class Wfs(http.server.BaseHTTPRequestHandler):
    seen: list = []
    fail_after: "int | None" = None  # feature requests for addresses answered before the service fails
    extra_address = False  # one more address, outside the area read
    streets = STREETS
    max_filter: "int | None" = None  # a filter longer than this refused (400), as Lower Saxony's gateway does

    def log_message(self, format, *args):  # noqa: A002
        pass

    def do_GET(self):
        q = {k: v[0] for k, v in urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query).items()}
        t, hits = q["TYPENAMES"], q.get("RESULTTYPE") == "hits"
        Wfs.seen.append((t, q.get("BBOX", ""), hits))
        if Wfs.max_filter is not None and len(q.get("FILTER", "")) > Wfs.max_filter:
            self.send_response(400)
            self.end_headers()
            return
        if t == "ad:Address":
            pts = ADDRESSES + ([("Address_X", 5000, 5000)] if Wfs.extra_address else [])
            if "BBOX" in q:
                x0, y0, x1, y1 = (float(v) for v in q["BBOX"].split(",")[:4])
                pts = [p for p in pts if x0 <= p[1] <= x1 and y0 <= p[2] <= y1]
            if not hits and Wfs.fail_after is not None:
                if Wfs.fail_after == 0:
                    self.send_response(503)
                    self.end_headers()
                    return
                Wfs.fail_after -= 1
            members = [member("Address", i, f"<gml:pos>{x} {y}</gml:pos>") for i, x, y in pts]
        elif t == "ad:ThoroughfareName":
            # the filters the script sends: an id's beginning, and with And/Not/Or the ones that go on with no digit
            f = q.get("FILTER", "")
            lits = re.findall(r"<fes:Literal>([^*<]*)\*</fes:Literal>", f)
            if "<fes:Not>" in f:
                inc, exc = (lits[0], lits[1:]) if "<fes:And>" in f else ("", lits)
            else:
                inc, exc = (lits[0] if lits else ""), []
            members = [member("ThoroughfareName", s) for s in Wfs.streets if s.startswith(inc) and not any(s.startswith(e) for e in exc)]
            # a second record under one id, counted, given by reference (as nine of Lower Saxony's are)
            if any(f'"{TWICE}"' in m for m in members):
                members.append(f'<wfs:member xlink:href="https://registry.example/id/{TWICE}"/>')
        else:
            members = [member("AdminUnitName", f"AdminUnitName_{a}") for a in ADMIN]
        body = collection(members, hits)
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def address_requests():
    return [b for t, b, hits in Wfs.seen if t == "ad:Address" and not hits]


def bbox(x, y, s):
    return f"{x},{y},{x + s},{y + s},urn:ogc:def:crs:EPSG::25832"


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
        return subprocess.run([sys.executable, "-I", SCRIPT, "ni", self.out, "--url", self.url, "--area", "0,0,4000,4000",
                               "--tile-m", "2000", "--split-above", "20", "--pause", "0", "--retry-pause", "0"],
                              capture_output=True, text=True)

    def test_tiles_streets_and_the_total(self):
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        with zipfile.ZipFile(self.out) as z:
            names = z.namelist()
            got = set(re.findall(r'gml:id="([^"]+)"', b"".join(z.read(n) for n in names).decode()))
        self.assertEqual(got, {i for i, _, _ in ADDRESSES} | {f"AdminUnitName_{a}" for a in ADMIN} | set(STREETS))
        # the street names: "03" split by its next digit, with the id that goes on with a letter beside them; the
        # other state's key and the key without its 0 as small pieces; the id with no digit beside the first split
        self.assertEqual(sorted(names), sorted(["admin.gml", "streets-031.gml", "streets-032.gml", "streets-033.gml",
                                                "streets-034.gml", "streets-03-rest.gml", "streets-04.gml", "streets-3.gml",
                                                "streets-all-rest.gml", "addresses-0-0-1000.gml", "addresses-1000-0-1000.gml",
                                                "addresses-1000-1000-1000.gml", "addresses-2000-0-2000.gml"]))
        # the full tile and the empty ones counted, never fetched
        self.assertEqual(sorted(address_requests()), sorted([bbox(0, 0, 1000), bbox(1000, 0, 1000),
                                                             bbox(1000, 1000, 1000), bbox(2000, 0, 2000)]))
        self.assertFalse(os.path.exists(self.out + ".parts"))

    def test_no_long_filter_where_no_id_goes_on_without_a_digit(self):
        # Lower Saxony's gateway refuses a filter of ten terms: where the counts of a beginning's ten digits add up to
        # its own, nothing is asked beyond them, and the run is whole
        Wfs.streets = [s for s in STREETS if s not in ("ThoroughfareName_03K18", "ThoroughfareName_X1")]
        Wfs.max_filter = 1500
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        with zipfile.ZipFile(self.out) as z:
            body = b"".join(z.read(n) for n in z.namelist() if n.startswith("streets-")).decode()
        self.assertEqual(set(re.findall(r'gml:id="([^"]+)"', body)), set(Wfs.streets))
        # and where some do, they are fetched by the long filter: refused there, the run fails and keeps its pieces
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
        self.assertEqual(len(first), 2 + 4, first)  # two answered, then four tries of the third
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
