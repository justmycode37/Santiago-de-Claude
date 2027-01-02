"""Serve the built app (apps/web/dist/) with gzip compression and ETag revalidation. Usage: python3 tools/serve.py [PORT] [BIND]"""

import functools, gzip, http.server, io, os, sys

ROOT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "apps", "web", "dist")
COMPRESS, _gzipped = {".html", ".js", ".css", ".json", ".geojson", ".svg", ".txt"}, {}


class Handler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "credentialless")
        super().end_headers()

    def send_head(self):
        path = self.translate_path(self.path)
        if os.path.isdir(path) and self.path.split("?", 1)[0].endswith("/"):
            path = os.path.join(path, "index.html")
        if (
            os.path.splitext(path)[1].lower() not in COMPRESS
            or "gzip" not in self.headers.get("Accept-Encoding", "")
            or not os.path.isfile(path)
        ):
            return super().send_head()
        st = os.stat(path)
        key, etag = (st.st_mtime_ns, st.st_size), f'"{st.st_mtime_ns:x}-{st.st_size:x}-gz"'
        is_304 = self.headers.get("If-None-Match") == etag
        if not is_304 and (not (cached := _gzipped.get(path)) or cached[:2] != key):
            cached = _gzipped[path] = (*key, gzip.compress(open(path, "rb").read(), 6))
        self.send_response(304 if is_304 else 200)
        for k, v in (
            (("ETag", etag),)
            if is_304
            else (
                ("Content-Type", self.guess_type(path)),
                ("Content-Encoding", "gzip"),
                ("Content-Length", str(len(cached[2]))),
                ("ETag", etag),
                ("Vary", "Accept-Encoding"),
            )
        ):
            self.send_header(k, v)
        self.end_headers()
        return None if is_304 else io.BytesIO(cached[2])


class Server(http.server.ThreadingHTTPServer):
    request_queue_size, daemon_threads = 128, True


def main():
    port, bind = int(sys.argv[1]) if len(sys.argv) > 1 else 8000, sys.argv[2] if len(sys.argv) > 2 else "127.0.0.1"
    if not os.path.isfile(os.path.join(ROOT, "index.html")):
        sys.exit("apps/web/dist/ is not built yet: run `npm install` and `npm run build` first")
    print(f"Serving {ROOT} at http://{'localhost' if bind in ('127.0.0.1', '0.0.0.0') else bind}:{port}/", flush=True)
    try:
        Server((bind, port), functools.partial(Handler, directory=ROOT)).serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
