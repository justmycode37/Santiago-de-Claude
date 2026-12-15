#!/usr/bin/env python3
"""fetch/mvo.py against a stand-in for Mobilitätsverbünde Österreich's portal: catalogue reading,
password grant, bearer download, missing/wrong account, 451 licence refusal, and keeping unchanged files.

    python3 -I scripts/test_mvo.py
"""
import http.server
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.parse

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fetch", "mvo.py")
FILE = b"PK\x05\x06" + b"\x00" * 18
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
            auth = self.headers.get("Authorization")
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
        cls.server.server_close()

    def run_it(self, tmp, data_set="66", refresh="0", env=None, secrets=None):
        full = {k: v for k, v in os.environ.items() if not k.startswith("KANTE_MVO_")}
        full.update({"KANTE_MVO_API": self.base + "/api", "KANTE_MVO_AUTH": self.base + "/auth/token"})
        full.update(env or {})
        dest = os.path.join(tmp, "mvo.zip")
        r = subprocess.run(
            [sys.executable, "-I", SCRIPT, "--id", data_set, "--dest", dest, "--year", "2027",
             "--secrets", secrets or os.path.join(tmp, "none"), "--refresh", refresh],
            env=full, capture_output=True, text=True, timeout=60,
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
            self.assertEqual(pathlib.Path(dest + ".part").read_bytes(), FILE)
            self.assertEqual(pathlib.Path(dest + ".part.url").read_text(encoding="utf-8").strip(), "data set 66, 2027, version 200, evu_2027.zip")
            self.assertEqual([s[:2] for s in Portal.seen], [("GET", "/api/data-sets?tagFilterModeInclusive=false"), ("POST", "/auth/token"), ("GET", "/api/data-sets/66/2027/file")])
            self.assertEqual(Portal.seen[0][2], None)
            self.assertEqual(Portal.seen[1][2:], (["dbp-public-ui"], ["password"]))
            self.assertEqual(Portal.seen[2][2], "Bearer tok-1")
            self.assertNotIn("s3cret", r.stdout + r.stderr)

    def test_secrets_file_and_the_newest_year(self):
        with tempfile.TemporaryDirectory() as tmp:
            secrets = pathlib.Path(tmp, "secrets")
            secrets.mkdir()
            (secrets / "mvo.json").write_text(json.dumps({"token": "tok-1"}), encoding="utf-8")
            Portal.seen.clear()
            r, _ = self.run_it(tmp, data_set="52", secrets=str(secrets))
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual([s[:2] for s in Portal.seen], [("GET", "/api/data-sets?tagFilterModeInclusive=false"), ("GET", "/api/data-sets/52/2026/file")])

    def test_wrong_account_and_licence(self):
        with tempfile.TemporaryDirectory() as tmp:
            cases = [
                ({"KANTE_MVO_USER": "anna", "KANTE_MVO_PASSWORD": "wrong"}, 1, ("no token",), "wrong"),
                ({"KANTE_MVO_TOKEN": "tok-stale"}, 1, ("401",), "tok-stale"),
                ({"KANTE_MVO_TOKEN": "tok-no-licence"}, 5, ("Datenlizenz Mobilitätsverbünde Österreich", "451"), "tok-no-licence"),
            ]
            for env, rc, wants, secret in cases:
                r, dest = self.run_it(tmp, env=env)
                self.assertEqual(r.returncode, rc)
                for w in wants:
                    self.assertIn(w, r.stderr)
                self.assertNotIn(secret, r.stderr)
                self.assertFalse(os.path.exists(dest + ".part"))

    def test_the_file_there_is_kept(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = pathlib.Path(tmp, "mvo.zip")
            dest.write_bytes(FILE)
            env = {"KANTE_MVO_TOKEN": "tok-1"}
            Portal.seen.clear()
            r, _ = self.run_it(tmp, env=env)
            self.assertEqual((r.returncode, Portal.seen), (3, []))
            pathlib.Path(str(dest) + ".url").write_text("data set 66, 2027, version 200, evu_2027.zip\n", encoding="utf-8")
            r, _ = self.run_it(tmp, refresh="1", env=env)
            self.assertEqual(r.returncode, 3)
            self.assertFalse(os.path.exists(str(dest) + ".part"))
            pathlib.Path(str(dest) + ".url").write_text("data set 66, 2027, version 199, evu_2027.zip\n", encoding="utf-8")
            r, _ = self.run_it(tmp, refresh="1", env=env)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertTrue(os.path.exists(str(dest) + ".part"))

    def test_a_data_set_without_a_version(self):
        with tempfile.TemporaryDirectory() as tmp:
            for ds, msg in (("9", "no version"), ("77", "no data set 77")):
                r, _ = self.run_it(tmp, data_set=ds, env={"KANTE_MVO_TOKEN": "tok-1"})
                self.assertEqual(r.returncode, 1)
                self.assertIn(msg, r.stderr)


if __name__ == "__main__":
    unittest.main()
