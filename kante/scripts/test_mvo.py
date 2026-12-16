#!/usr/bin/env python3
"""Tests fetch/mvo.py against a mock Mobilitätsverbünde Österreich portal: catalogue lookup, password grant,
bearer download, missing/wrong credentials, unaccepted licence (451), and keeping an up-to-date file.

    python3 -I scripts/test_mvo.py
"""
import json, os, pathlib, sys, unittest, urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mock_http import MockHandler, MockHttpCase

FILE = b"PK\x05\x06" + b"\x00" * 18  # empty zip stand-in
ver = lambda y, vid, name: {"active": True, "year": y, "dataSetVersion": {"id": vid, "deleted": False, "file": {"originalName": name}}}
CATALOGUE = [
    {"id": "66", "activeVersions": [ver("2026", "100", "old_2026.zip"), ver("2027", "200", "evu_2027.zip")]},
    {"id": "52", "activeVersions": [ver("2026", "7", "vor_2026.zip")]},
    {"id": "9", "activeVersions": []},
]


class Portal(MockHandler):
    seen = []

    def do_POST(self):
        form = urllib.parse.parse_qs(self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode())
        Portal.seen.append(("POST", self.path, form.get("client_id"), form.get("grant_type")))
        if self.path == "/auth/token" and form.get("username") == ["anna"] and form.get("password") == ["s3cret&=ä"]:
            self.answer(200, json.dumps({"access_token": "tok-1"}).encode(), "application/json")
        else: self.answer(401, b'{"error": "invalid_grant"}', "application/json")

    def do_GET(self):
        auth = self.headers.get("Authorization"); Portal.seen.append(("GET", self.path, auth))
        if self.path.startswith("/api/data-sets?"): self.answer(200, json.dumps(CATALOGUE).encode(), "application/json")
        elif self.path in ("/api/data-sets/66/2027/file", "/api/data-sets/52/2026/file"):
            if auth == "Bearer tok-1": self.answer(200, FILE, "application/zip")
            elif auth == "Bearer tok-no-licence":
                self.answer(451, json.dumps({"errorText": {"key": 18}, "message": "The user is not allowed to download the requested data set"}).encode(), "application/json")
            else: self.answer(401)
        else: self.answer(404)


class Mvo(MockHttpCase):
    handler_cls = Portal
    def setUp(self): super().setUp(); Portal.seen.clear()

    def run_it(self, data_set="66", refresh="0", env=None, secrets=None):
        full = {k: v for k, v in os.environ.items() if not k.startswith("KANTE_MVO_")}
        full.update({"KANTE_MVO_API": self.base + "/api", "KANTE_MVO_AUTH": self.base + "/auth/token", **(env or {})})
        dest = os.path.join(self.tmp.name, "mvo.zip")
        return self.run_py("fetch/mvo.py", ["--id", data_set, "--dest", dest, "--year", "2027",
                                            "--secrets", secrets or os.path.join(self.tmp.name, "none"), "--refresh", refresh],
                           env=full, flags=("-X", "utf8", "-I")), dest

    def test_no_account(self):
        r, dest = self.run_it()
        self.assertEqual((r.returncode, os.path.exists(dest + ".part"), Portal.seen), (4, False, []), "nothing is asked without an account")

    def test_password_grant_and_download(self):
        r, dest = self.run_it(env={"KANTE_MVO_USER": "anna", "KANTE_MVO_PASSWORD": "s3cret&=ä"})
        self.assertEqual((r.returncode, pathlib.Path(dest + ".part").read_bytes(), pathlib.Path(dest + ".part.url").read_text(encoding="utf-8").strip()),
                         (0, FILE, "data set 66, 2027, version 200, evu_2027.zip"), r.stderr)
        self.assertEqual([s[:2] for s in Portal.seen], [("GET", "/api/data-sets?tagFilterModeInclusive=false"), ("POST", "/auth/token"), ("GET", "/api/data-sets/66/2027/file")])
        self.assertEqual((Portal.seen[0][2], Portal.seen[1][2:], Portal.seen[2][2]), (None, (["dbp-public-ui"], ["password"]), "Bearer tok-1"))
        self.assertNotIn("s3cret", r.stdout + r.stderr)

    def test_secrets_file_and_the_newest_year(self):
        secrets = os.path.join(self.tmp.name, "secrets"); os.mkdir(secrets)
        pathlib.Path(secrets, "mvo.json").write_text(json.dumps({"token": "tok-1"}), encoding="utf-8")
        r, _ = self.run_it(data_set="52", secrets=secrets)  # data set 52 has no 2027 yet -> newest year, no sign-in
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([s[:2] for s in Portal.seen], [("GET", "/api/data-sets?tagFilterModeInclusive=false"), ("GET", "/api/data-sets/52/2026/file")])

    def test_wrong_account_and_licence(self):
        for env, code, needles, secret in [
            ({"KANTE_MVO_USER": "anna", "KANTE_MVO_PASSWORD": "wrong"}, 1, ["no token"], "wrong"),
            ({"KANTE_MVO_TOKEN": "tok-stale"}, 1, ["401"], "tok-stale"),
            ({"KANTE_MVO_TOKEN": "tok-no-licence"}, 5, ["Datenlizenz Mobilitätsverbünde Österreich", "451"], "tok-no-licence"),
        ]:
            r, dest = self.run_it(env=env); self.assertEqual((r.returncode, os.path.exists(dest + ".part")), (code, False))
            for needle in needles: self.assertIn(needle, r.stderr)
            self.assertNotIn(secret, r.stderr)

    def test_the_file_there_is_kept(self):
        dest, env = os.path.join(self.tmp.name, "mvo.zip"), {"KANTE_MVO_TOKEN": "tok-1"}
        pathlib.Path(dest).write_bytes(FILE)
        r, _ = self.run_it(env=env); self.assertEqual((r.returncode, Portal.seen), (3, []))  # without --refresh nothing is asked
        pathlib.Path(dest + ".url").write_text("data set 66, 2027, version 200, evu_2027.zip\n", encoding="utf-8")
        r, _ = self.run_it(refresh="1", env=env); self.assertEqual((r.returncode, os.path.exists(dest + ".part")), (3, False))
        pathlib.Path(dest + ".url").write_text("data set 66, 2027, version 199, evu_2027.zip\n", encoding="utf-8")
        r, _ = self.run_it(refresh="1", env=env); self.assertEqual((r.returncode, os.path.exists(dest + ".part")), (0, True), r.stderr)

    def test_a_data_set_without_a_version(self):
        for ds, needle in [("9", "no version"), ("77", "no data set 77")]:
            r, _ = self.run_it(data_set=ds, env={"KANTE_MVO_TOKEN": "tok-1"})
            self.assertEqual(r.returncode, 1); self.assertIn(needle, r.stderr)


if __name__ == "__main__": unittest.main()
