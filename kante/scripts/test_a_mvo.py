#!/usr/bin/env python3
"""fetch/a_mvo.py against a stand-in for Mobilitätsverbünde Österreich's portal (there was no account to try the
real one with): the catalogue's reading, the password grant, the bearer download, and what happens without an
account, with a wrong one, and when the file there is the data set's version already.

    python3 -I scripts/test_a_mvo.py
"""
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "fetch", "a_mvo.py")
FILE = b"PK\x05\x06" + b"\x00" * 18  # an empty zip: the stand-in's "timetable"
CATALOGUE = [
    {
        "id": "66",
        "activeVersions": [
            {"active": True, "year": "2026", "dataSetVersion": {"id": "100", "deleted": False, "file": {"originalName": "old_2026.zip"}}},
            {"active": True, "year": "2027", "dataSetVersion": {"id": "200", "deleted": False, "file": {"originalName": "evu_2027.zip"}}},
        ],
    },
    {"id": "52", "activeVersions": [{"active": True, "year": "2026", "dataSetVersion": {"id": "7", "deleted": False, "file": {"originalName": "vor_2026.zip"}}}]},
    {"id": "9", "activeVersions": []},
]


class Portal(http.server.BaseHTTPRequestHandler):
    seen = []

    def log_message(self, *_):
        pass

    def answer(self, code, body=b"", kind="application/json"):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        form = urllib.parse.parse_qs(self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode())
        Portal.seen.append(("POST", self.path, form.get("client_id"), form.get("grant_type")))
        if self.path == "/auth/token" and form.get("username") == ["anna"] and form.get("password") == ["s3cret&=ä"]:
            self.answer(200, json.dumps({"access_token": "tok-1"}).encode())
        else:
            self.answer(401, b'{"error": "invalid_grant"}')

    def do_GET(self):
        Portal.seen.append(("GET", self.path, self.headers.get("Authorization")))
        if self.path.startswith("/api/data-sets?"):
            self.answer(200, json.dumps(CATALOGUE).encode())
        elif self.path in ("/api/data-sets/66/2027/file", "/api/data-sets/52/2026/file"):
            if self.headers.get("Authorization") == "Bearer tok-1":
                self.answer(200, FILE, "application/zip")
            elif self.headers.get("Authorization") == "Bearer tok-no-licence":
                # as the portal answered on 14 December 2026, before the account had accepted the licence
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

    def run_it(self, tmp, data_set="66", refresh="0", env=None, secrets=None):
        full = {k: v for k, v in os.environ.items() if not k.startswith("KANTE_MVO_")}
        full.update({"KANTE_MVO_API": self.base + "/api", "KANTE_MVO_AUTH": self.base + "/auth/token"})
        full.update(env or {})
        dest = os.path.join(tmp, "mvo.zip")
        r = subprocess.run(
            [sys.executable, "-I", SCRIPT, "--id", data_set, "--dest", dest, "--year", "2027", "--secrets", secrets or os.path.join(tmp, "none"), "--refresh", refresh],
            env=full,
            capture_output=True,
            text=True,
            timeout=60,
        )
        return r, dest

    def test_no_account(self):
        with tempfile.TemporaryDirectory() as tmp:
            Portal.seen.clear()
            r, dest = self.run_it(tmp)
            self.assertEqual(r.returncode, 4)
            self.assertFalse(os.path.exists(dest + ".part"))
            self.assertEqual(Portal.seen, [], "nothing is asked without an account")

    def test_password_grant_and_download(self):
        with tempfile.TemporaryDirectory() as tmp:
            Portal.seen.clear()
            r, dest = self.run_it(tmp, env={"KANTE_MVO_USER": "anna", "KANTE_MVO_PASSWORD": "s3cret&=ä"})
            self.assertEqual(r.returncode, 0, r.stderr)
            with open(dest + ".part", "rb") as f:
                self.assertEqual(f.read(), FILE)
            with open(dest + ".part.url", encoding="utf-8") as f:
                self.assertEqual(f.read().strip(), "data set 66, 2027, version 200, evu_2027.zip")
            # the timetable year in force, not the other; the portal's client; the token on the file only
            self.assertEqual([s[:2] for s in Portal.seen], [("GET", "/api/data-sets?tagFilterModeInclusive=false"), ("POST", "/auth/token"), ("GET", "/api/data-sets/66/2027/file")])
            self.assertEqual(Portal.seen[0][2], None)
            self.assertEqual(Portal.seen[1][2:], (["dbp-public-ui"], ["password"]))
            self.assertEqual(Portal.seen[2][2], "Bearer tok-1")
            self.assertNotIn("s3cret", r.stdout + r.stderr)

    def test_secrets_file_and_the_newest_year(self):
        with tempfile.TemporaryDirectory() as tmp:
            secrets = os.path.join(tmp, "secrets")
            os.mkdir(secrets)
            with open(os.path.join(secrets, "mvo.json"), "w", encoding="utf-8") as f:
                json.dump({"token": "tok-1"}, f)
            Portal.seen.clear()
            # data set 52 has no 2027 yet: its newest year, and no sign-in when a token is given
            r, dest = self.run_it(tmp, data_set="52", secrets=secrets)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual([s[:2] for s in Portal.seen], [("GET", "/api/data-sets?tagFilterModeInclusive=false"), ("GET", "/api/data-sets/52/2026/file")])

    def test_wrong_account_keeps_what_there_is(self):
        with tempfile.TemporaryDirectory() as tmp:
            r, dest = self.run_it(tmp, env={"KANTE_MVO_USER": "anna", "KANTE_MVO_PASSWORD": "wrong"})
            self.assertEqual(r.returncode, 1)
            self.assertIn("no token", r.stderr)
            self.assertNotIn("wrong", r.stderr)
            self.assertFalse(os.path.exists(dest + ".part"))
            r, dest = self.run_it(tmp, env={"KANTE_MVO_TOKEN": "tok-stale"})
            self.assertEqual(r.returncode, 1)
            self.assertIn("401", r.stderr)
            self.assertNotIn("tok-stale", r.stderr)
            self.assertFalse(os.path.exists(dest + ".part"))

    def test_licence_not_accepted(self):
        with tempfile.TemporaryDirectory() as tmp:
            r, dest = self.run_it(tmp, env={"KANTE_MVO_TOKEN": "tok-no-licence"})
            self.assertEqual(r.returncode, 5)
            self.assertIn("Datenlizenz Mobilitätsverbünde Österreich", r.stderr)
            self.assertIn("451", r.stderr)
            self.assertNotIn("tok-no-licence", r.stderr)
            self.assertFalse(os.path.exists(dest + ".part"))

    def test_the_file_there_is_kept(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = os.path.join(tmp, "mvo.zip")
            with open(dest, "wb") as f:
                f.write(FILE)
            env = {"KANTE_MVO_TOKEN": "tok-1"}
            # without --refresh nothing is asked
            Portal.seen.clear()
            r, _ = self.run_it(tmp, env=env)
            self.assertEqual((r.returncode, Portal.seen), (3, []))
            # with it, the version there is not fetched again; another is
            with open(dest + ".url", "w", encoding="utf-8") as f:
                f.write("data set 66, 2027, version 200, evu_2027.zip\n")
            r, _ = self.run_it(tmp, refresh="1", env=env)
            self.assertEqual(r.returncode, 3)
            self.assertFalse(os.path.exists(dest + ".part"))
            with open(dest + ".url", "w", encoding="utf-8") as f:
                f.write("data set 66, 2027, version 199, evu_2027.zip\n")
            r, _ = self.run_it(tmp, refresh="1", env=env)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertTrue(os.path.exists(dest + ".part"))

    def test_a_data_set_without_a_version(self):
        with tempfile.TemporaryDirectory() as tmp:
            r, _ = self.run_it(tmp, data_set="9", env={"KANTE_MVO_TOKEN": "tok-1"})
            self.assertEqual(r.returncode, 1)
            self.assertIn("no version", r.stderr)
            r, _ = self.run_it(tmp, data_set="77", env={"KANTE_MVO_TOKEN": "tok-1"})
            self.assertIn("no data set 77", r.stderr)


if __name__ == "__main__":
    unittest.main()
