"""Shared ThreadingHTTPServer mock harness for kante/scripts/test_*.py."""
import http.server, os, subprocess, sys, tempfile, threading, unittest


class MockHandler(http.server.BaseHTTPRequestHandler):
    log_message = lambda self, *_: None
    def answer(self, code, body=b"", kind=None):
        self.send_response(code)
        if kind: self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body))); self.end_headers()
        if body: self.wfile.write(body)


class MockHttpCase(unittest.TestCase):
    handler_cls = None

    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), cls.handler_cls)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.base = f"http://127.0.0.1:{cls.server.server_address[1]}"

    @classmethod
    def tearDownClass(cls): cls.server.shutdown(); cls.server.server_close()

    def setUp(self): self.tmp = tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)

    def run_py(self, script, args, env=None, flags=("-I",)):
        return subprocess.run([sys.executable, *flags, os.path.join(os.path.dirname(os.path.abspath(__file__)), script), *args],
                              env=env, capture_output=True, text=True, encoding="utf-8", timeout=60)
