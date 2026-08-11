"""Local reader server: viewer UI + library API + image files + download API.

Stdlib only. The download API lets the browser UI (desktop, or a phone on
the same wifi) search sources and pull manga into the library without
touching the terminal.
"""

from __future__ import annotations

import itertools
import json
import mimetypes
import threading
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from importlib import resources
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit

from .library import parse_chapter_selection, scan_library

mimetypes.add_type("audio/mp4", ".m4a")

VIEWER_ASSETS = {
    "index.html": "text/html; charset=utf-8",
    "manifest.webmanifest": "application/manifest+json",
    "sw.js": "text/javascript",
    "icon-180.png": "image/png",
    "icon-192.png": "image/png",
    "icon-512.png": "image/png",
}

_jobs: dict[int, dict] = {}
_jobs_lock = threading.Lock()
_job_seq = itertools.count(1)


def _viewer_asset(name: str) -> bytes:
    return resources.files("mangavault").joinpath(f"viewer/{name}").read_bytes()


def start_download_job(root: Path, source_name: str, target: str,
                       chapters_spec: str | None) -> int:
    from .cli import SOURCES
    from .downloader import download_manga

    jid = next(_job_seq)
    job = {
        "id": jid, "source": source_name, "target": target, "title": target,
        "status": "running", "log": [], "started": time.time(),
    }
    with _jobs_lock:
        _jobs[jid] = job

    def log(msg: str) -> None:
        line = msg.strip()
        if not line:
            return
        with _jobs_lock:
            job["log"].append(line)
            del job["log"][:-20]

    def run() -> None:
        try:
            with SOURCES[source_name]() as dex:
                if dex.is_id(target):
                    manga = dex.manga(target)
                else:
                    results = dex.search(target, limit=1)
                    if not results:
                        raise RuntimeError(f"no {source_name} match for {target!r}")
                    manga = dex.manga(results[0]["id"])
                job["title"] = manga["title"]
                log("fetching chapter list ...")
                chapters = dex.chapters(manga["id"])
                if not chapters:
                    raise RuntimeError("no chapters found")
                select = parse_chapter_selection(chapters_spec)
                download_manga(dex, manga, chapters, root, select, log=log)
            job["status"] = "done"
        except Exception as e:  # job thread: report, never raise
            job["status"] = "error"
            log(f"error: {e}")

    threading.Thread(target=run, daemon=True, name=f"download-{jid}").start()
    return jid


def make_handler(root: Path) -> type[BaseHTTPRequestHandler]:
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

        def _json(self, obj: object, code: int = 200) -> None:
            self._send(code, "application/json", json.dumps(obj).encode())

        def do_GET(self) -> None:  # noqa: N802 (http.server API)
            path = unquote(urlsplit(self.path).path)
            try:
                if path in ("/", "/index.html"):
                    self._send(200, VIEWER_ASSETS["index.html"], _viewer_asset("index.html"))
                elif path.lstrip("/") in VIEWER_ASSETS:
                    name = path.lstrip("/")
                    self._send(200, VIEWER_ASSETS[name], _viewer_asset(name))
                elif path == "/api/library":
                    self._json(scan_library(root))
                elif path == "/api/caps":
                    from .cli import SOURCES
                    self._json({"download": True, "sources": list(SOURCES)})
                elif path == "/api/search":
                    self._search()
                elif path == "/api/jobs":
                    with _jobs_lock:
                        jobs = sorted(_jobs.values(), key=lambda j: -j["id"])
                        self._json([{**j, "log": j["log"][-3:]} for j in jobs])
                elif path.startswith("/files/"):
                    self._serve_file(path[len("/files/"):])
                else:
                    self._send(404, "text/plain", b"not found")
            except (BrokenPipeError, ConnectionResetError):
                pass

        def do_POST(self) -> None:  # noqa: N802
            path = unquote(urlsplit(self.path).path)
            try:
                if path == "/api/download":
                    from .cli import SOURCES
                    length = int(self.headers.get("Content-Length") or 0)
                    try:
                        data = json.loads(self.rfile.read(length) or b"{}")
                    except json.JSONDecodeError:
                        self._json({"error": "invalid JSON"}, 400)
                        return
                    target = str(data.get("id") or data.get("query") or "").strip()
                    source = data.get("source") or "weebcentral"
                    if not target or source not in SOURCES:
                        self._json({"error": "need id/query and a valid source"}, 400)
                        return
                    jid = start_download_job(root, source, target, data.get("chapters"))
                    self._json({"job": jid})
                else:
                    self._send(404, "text/plain", b"not found")
            except (BrokenPipeError, ConnectionResetError):
                pass

        def _search(self) -> None:
            from .cli import SOURCES
            qs = parse_qs(urlsplit(self.path).query)
            q = (qs.get("q") or [""])[0].strip()
            source = (qs.get("source") or ["weebcentral"])[0]
            if not q or source not in SOURCES:
                self._json({"error": "need ?q= and a valid ?source="}, 400)
                return
            try:
                with SOURCES[source]() as dex:
                    results = dex.search(q, limit=12)
                self._json({"results": results})
            except Exception as e:
                self._json({"error": str(e)}, 502)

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
