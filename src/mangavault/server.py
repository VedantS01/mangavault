"""Local reader server: viewer UI + library API + image files. Stdlib only."""

from __future__ import annotations

import json
import mimetypes
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from importlib import resources
from pathlib import Path
from urllib.parse import unquote, urlsplit

from .library import scan_library

mimetypes.add_type("audio/mp4", ".m4a")


def _viewer_html() -> bytes:
    return (
        resources.files("mangavault").joinpath("viewer/index.html").read_bytes()
    )


def make_handler(root: Path) -> type[BaseHTTPRequestHandler]:
    viewer = _viewer_html()

    class Handler(BaseHTTPRequestHandler):
        server_version = "MangaVault"

        def log_message(self, fmt: str, *args: object) -> None:
            pass  # keep the terminal quiet while reading

        def _send(self, code: int, ctype: str, body: bytes, cache: str = "no-store") -> None:
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", cache)
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:  # noqa: N802 (http.server API)
            path = unquote(urlsplit(self.path).path)
            try:
                if path in ("/", "/index.html"):
                    self._send(200, "text/html; charset=utf-8", viewer)
                elif path == "/api/library":
                    body = json.dumps(scan_library(root)).encode()
                    self._send(200, "application/json", body)
                elif path.startswith("/files/"):
                    self._serve_file(path[len("/files/"):])
                else:
                    self._send(404, "text/plain", b"not found")
            except (BrokenPipeError, ConnectionResetError):
                pass

        def _serve_file(self, rel: str) -> None:
            target = (root / rel).resolve()
            try:
                target.relative_to(root.resolve())
            except ValueError:
                self._send(403, "text/plain", b"forbidden")
                return
            if not target.is_file():
                self._send(404, "text/plain", b"not found")
                return
            ctype = mimetypes.guess_type(target.name)[0] or "application/octet-stream"
            self._send(200, ctype, target.read_bytes(), cache="max-age=31536000, immutable")

    return Handler


def _lan_ip() -> str | None:
    import socket

    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("8.8.8.8", 80))  # no packets sent; just picks a route
            return s.getsockname()[0]
    except OSError:
        return None


def serve(
    root: Path, port: int = 8787, open_browser: bool = True, host: str = "127.0.0.1"
) -> None:
    server = ThreadingHTTPServer((host, port), make_handler(root))
    url = f"http://127.0.0.1:{port}/"
    print(f"MangaVault reader on {url}  (library: {root})")
    if host not in ("127.0.0.1", "localhost"):
        lan = _lan_ip()
        if lan:
            print(f"on your phone (same wifi): http://{lan}:{port}/")
    print("Ctrl-C to stop.")
    if open_browser:
        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nbye")
    finally:
        server.server_close()
