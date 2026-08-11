import json
import threading
import time
import urllib.error
import urllib.request

import pytest

import mangavault.cli as cli
from mangavault.server import ThreadingHTTPServer, make_handler


class FakeSource:
    name = "fake"

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        pass

    @staticmethod
    def is_id(s):
        return s == "FAKEID01"

    def search(self, title, limit=10, ratings=None):
        return [{
            "id": "FAKEID01", "title": "Fake Manga", "year": 2020,
            "status": "completed", "content_rating": None,
            "description": "d", "cover_url": None,
        }]

    def manga(self, manga_id):
        return self.search("")[0]

    def chapters(self, manga_id, lang="en"):
        return [{
            "id": "c1", "number": "1", "title": "", "volume": None,
            "pages": 2, "external": False, "group": None,
        }]

    def page_urls(self, chapter_id, data_saver=False):
        return ["fake://a/001.png", "fake://a/002.png"]

    def fetch_bytes(self, url):
        return b"fakeimagebytes"


@pytest.fixture
def api(tmp_path, monkeypatch):
    monkeypatch.setitem(cli.SOURCES, "fake", FakeSource)
    server = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(tmp_path))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_address[1]}"

    def call(path, body=None):
        if body is None:
            req = urllib.request.Request(base + path)
        else:
            req = urllib.request.Request(
                base + path, data=json.dumps(body).encode(),
                headers={"Content-Type": "application/json"}, method="POST",
            )
        with urllib.request.urlopen(req) as r:
            return json.loads(r.read())

    yield call, tmp_path
    server.shutdown()


def test_caps_and_search(api):
    call, _root = api
    caps = call("/api/caps")
    assert caps["download"] is True and "fake" in caps["sources"]
    res = call("/api/search?q=anything&source=fake")["results"]
    assert res[0]["title"] == "Fake Manga"


def test_download_job_end_to_end(api):
    call, root = api
    jid = call("/api/download", {"id": "FAKEID01", "source": "fake"})["job"]
    for _ in range(100):
        jobs = call("/api/jobs")
        job = next(j for j in jobs if j["id"] == jid)
        if job["status"] != "running":
            break
        time.sleep(0.1)
    assert job["status"] == "done", job
    assert job["title"] == "Fake Manga"

    manifest = json.loads((root / "fake-manga" / "manifest.json").read_text())
    assert len(manifest["chapters"]) == 1
    page = root / "fake-manga" / "ch-0001" / "001.png"
    assert page.read_bytes() == b"fakeimagebytes"
    # library API sees the new manga
    lib = call("/api/library")
    assert any(m["slug"] == "fake-manga" for m in lib)


def test_download_rejects_bad_source(api):
    call, _root = api
    try:
        call("/api/download", {"id": "x", "source": "nope"})
        raise AssertionError("expected HTTP 400")
    except urllib.error.HTTPError as e:
        assert e.code == 400
