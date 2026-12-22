#!/usr/bin/env python3
"""Serve a local Flutter build with the headers required by threaded WASM."""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class WebHandler(SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        super().end_headers()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=3000)
    parser.add_argument("--directory", type=Path, default=Path("example/build/web"))
    options = parser.parse_args()
    if not options.directory.is_dir():
        parser.error(f"build directory not found: {options.directory}")
    handler = partial(WebHandler, directory=str(options.directory.resolve()))
    with ThreadingHTTPServer((options.host, options.port), handler) as server:
        print(f"Serving {options.directory} at http://{options.host}:{options.port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
