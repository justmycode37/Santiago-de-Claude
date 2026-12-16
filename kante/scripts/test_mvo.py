#!/usr/bin/env python3
"""Tests fetch/mvo.py against a mock Mobilitätsverbünde Österreich portal: catalogue lookup, password grant,
bearer download, missing/wrong credentials, unaccepted licence (451), and keeping an up-to-date file.

    python3 -I scripts/test_mvo.py
"""
import http.server, json, os, subprocess, sys, tempfile, threading, unittest, urllib.parse

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fetch", "mvo.py")
FILE = b"PK\x05\x06" + b"\x00" * 18  # empty zip stand-in
ver = lambda y, vid, name: {"active": True, "year": y, "dataSetVersion": {"id": vid, "deleted": False, "file": {"originalName": name}}}
CATALOGUE = [
    {"id": "66", "activeVersions": [ver("2026", "100", "old_2026.zip"), ver("2027", "200", "evu_2027.zip")]},
    {"id": "52", "activeVersions": [ver("2026", "7", "vor_2026.zip")]},
    {"id": "9", "activeVersions": []},
]


class Portal(http.server.BaseHTTPRequestHandler):
    seen = []

    def log_message(self, *_):
        pass

    def answer(self, code, body=b"", kind="application/json"):
        self.send_response(code); self.send_header("Content-Type", kind); self.send_header("Content-Length", str(len(body)))
        self.end_headers(); self.wfile.write(body)

    def do_POST(self):
        form = urllib.parse.parse_qs(self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode())
        Portal.seen.append(("POST", self.path, form.get("client_id"), form.get("grant_type")))
        if self.path == "/auth/token" and form.get("username") == ["anna"] and form.get("password") == ["s3cret&=ä"]:
            self.answer(200, json.dumps({"access_token": "tok-1"}).encode())
        else:
            self.answer(401, b'{"error": "invalid_grant"}')

    def do_GET(self):
        auth = self.headers.get("Authorization")
        Portal.seen.append(("GET", self.path, auth))
        if self.path.startswith("/api/data-sets?"):
            self.answer(200, json.dumps(CATALOGUE).encode())
        elif self.path in ("/api/data-sets/66/2027/file", "/api/data-sets/52/2026/file"):
            if auth == "Bearer tok-1":
                self.answer(200, FILE, "application/zip")
            elif auth == "Bearer tok-no-licence":
                self.answer(451, json.dumps({"errorText": {"key": 18}, "message": "The user is not allowed to download the requested data set"}).encode())
            else:
                self.answer(401)
        else:
            self.answer(404)


class Mvo(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Portal)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.base = f"http://127.0.0.1:{cls.server.server_address[1]}"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def setUp(self):
        Portal.seen.clear()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def run_it(self, data_set="66", refresh="0", env=None, secrets=None):
        full = {k: v for k, v in os.environ.items() if not k.startswith("KANTE_MVO_")}
        full.update({"KANTE_MVO_API": self.base + "/api", "KANTE_MVO_AUTH": self.base + "/auth/token", **(env or {})})
        dest = os.path.join(self.tmp.name, "mvo.zip")
        r = subprocess.run(
            [sys.executable, "-X", "utf8", "-I", SCRIPT, "--id", data_set, "--dest", dest, "--year", "2027",
             "--secrets", secrets or os.path.join(self.tmp.name, "none"), "--refresh", refresh],
            env=full, capture_output=True, text=True, encoding="utf-8", timeout=60,
        )
        return r, dest

    def test_no_account(self):
        r, dest = self.run_it()
        self.assertEqual(r.returncode, 4)
        self.assertFalse(os.path.exists(dest + ".part"))
        self.assertEqual(Portal.seen, [], "nothing is asked without an account")

    def test_password_grant_and_download(self):
        r, dest = self.run_it(env={"KANTE_MVO_USER": "anna", "KANTE_MVO_PASSWORD": "s3cret&=ä"})
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(dest + ".part", "rb") as f:
            self.assertEqual(f.read(), FILE)
        with open(dest + ".part.url", encoding="utf-8") as f:
            self.assertEqual(f.read().strip(), "data set 66, 2027, version 200, evu_2027.zip")
        self.assertEqual([s[:2] for s in Portal.seen], [("GET", "/api/data-sets?tagFilterModeInclusive=false"), ("POST", "/auth/token"), ("GET", "/api/data-sets/66/2027/file")])
        self.assertEqual((Portal.seen[0][2], Portal.seen[1][2:], Portal.seen[2][2]), (None, (["dbp-public-ui"], ["password"]), "Bearer tok-1"))
        self.assertNotIn("s3cret", r.stdout + r.stderr)

    def test_secrets_file_and_the_newest_year(self):
        secrets = os.path.join(self.tmp.name, "secrets")
        os.mkdir(secrets)
        with open(os.path.join(secrets, "mvo.json"), "w", encoding="utf-8") as f:
            json.dump({"token": "tok-1"}, f)
        r, _ = self.run_it(data_set="52", secrets=secrets)  # data set 52 has no 2027 yet -> newest year, no sign-in
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([s[:2] for s in Portal.seen], [("GET", "/api/data-sets?tagFilterModeInclusive=false"), ("GET", "/api/data-sets/52/2026/file")])

    def test_wrong_account_keeps_what_there_is(self):
        for env, needle, secret in [
            ({"KANTE_MVO_USER": "anna", "KANTE_MVO_PASSWORD": "wrong"}, "no token", "wrong"),
            ({"KANTE_MVO_TOKEN": "tok-stale"}, "401", "tok-stale"),
        ]:
            r, dest = self.run_it(env=env)
            self.assertEqual(r.returncode, 1)
            self.assertIn(needle, r.stderr)
            self.assertNotIn(secret, r.stderr)
            self.assertFalse(os.path.exists(dest + ".part"))

    def test_licence_not_accepted(self):
        r, dest = self.run_it(env={"KANTE_MVO_TOKEN": "tok-no-licence"})
        self.assertEqual(r.returncode, 5)
        self.assertIn("Datenlizenz Mobilitätsverbünde Österreich", r.stderr)
        self.assertIn("451", r.stderr)
        self.assertNotIn("tok-no-licence", r.stderr)
        self.assertFalse(os.path.exists(dest + ".part"))

    def test_the_file_there_is_kept(self):
        dest = os.path.join(self.tmp.name, "mvo.zip")
        with open(dest, "wb") as f:
            f.write(FILE)
        env = {"KANTE_MVO_TOKEN": "tok-1"}
        r, _ = self.run_it(env=env)  # without --refresh nothing is asked
        self.assertEqual((r.returncode, Portal.seen), (3, []))
        with open(dest + ".url", "w", encoding="utf-8") as f:
            f.write("data set 66, 2027, version 200, evu_2027.zip\n")
        r, _ = self.run_it(refresh="1", env=env)
        self.assertEqual(r.returncode, 3)
        self.assertFalse(os.path.exists(dest + ".part"))
        with open(dest + ".url", "w", encoding="utf-8") as f:
            f.write("data set 66, 2027, version 199, evu_2027.zip\n")
        r, _ = self.run_it(refresh="1", env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(os.path.exists(dest + ".part"))

    def test_a_data_set_without_a_version(self):
        for ds, needle in [("9", "no version"), ("77", "no data set 77")]:
            r, _ = self.run_it(data_set=ds, env={"KANTE_MVO_TOKEN": "tok-1"})
            self.assertEqual(r.returncode, 1)
            self.assertIn(needle, r.stderr)


if __name__ == "__main__":
    unittest.main()
