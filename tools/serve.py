"""Serve the built app (dist/) with gzip compression and ETag revalidation.

Usage: python3 tools/serve.py [PORT] [BIND]
"""
import gzip, http.server, io, os, sys

ROOT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "dist")
COMPRESS = {".html", ".js", ".css", ".json", ".geojson", ".svg", ".txt"}
_gzipped = {}

class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=ROOT, **kwargs)

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def send_head(self):
        path = self.translate_path(self.path)
        if os.path.isdir(path):
            if not self.path.split("?", 1)[0].endswith("/"):
                return super().send_head()
            path = os.path.join(path, "index.html")
        if os.path.splitext(path)[1].lower() not in COMPRESS or "gzip" not in self.headers.get("Accept-Encoding", "") or not os.path.isfile(path):
            return super().send_head()
        st = os.stat(path)
        etag = f'"{st.st_mtime_ns:x}-{st.st_size:x}-gz"'
        if self.headers.get("If-None-Match") == etag:
            self.send_response(304)
            self.send_header("ETag", etag)
            self.end_headers()
            return None
        cached = _gzipped.get(path)
        if not cached or cached[:2] != (st.st_mtime_ns, st.st_size):
            cached = _gzipped[path] = (st.st_mtime_ns, st.st_size, gzip.compress(open(path, "rb").read(), 6))
        body = cached[2]
        self.send_response(200)
        for k, v in (("Content-Type", self.guess_type(path)), ("Content-Encoding", "gzip"),
                     ("Content-Length", str(len(body))), ("ETag", etag), ("Vary", "Accept-Encoding")):
            self.send_header(k, v)
        self.end_headers()
        return io.BytesIO(body)

class Server(http.server.ThreadingHTTPServer):
    request_queue_size, daemon_threads = 128, True

def main():
    port, bind = int(sys.argv[1]) if len(sys.argv) > 1 else 8000, sys.argv[2] if len(sys.argv) > 2 else "127.0.0.1"
    if not os.path.isfile(os.path.join(ROOT, "index.html")):
        sys.exit("dist/ is not built yet: run `npm install` and `npm run build` first")
    print(f"Serving {ROOT} at http://{'localhost' if bind in ('127.0.0.1', '0.0.0.0') else bind}:{port}/", flush=True)
    try:
        Server((bind, port), Handler).serve_forever()
    except KeyboardInterrupt:
        pass

if __name__ == "__main__":
    main()
