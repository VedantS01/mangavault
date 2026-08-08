"""WeebCentral source (successor to MangaSee): lightweight HTML parsing,
same client interface as `mangadex.MangaDex`.

Chapter page counts are unknown until a chapter's image list is resolved,
so `chapters()` reports pages=0 (= unknown).
"""

from __future__ import annotations

import re
import time
from typing import Any

import httpx

from .mangadex import MangaDexError as SourceError
from .mangadex import chapter_sort_key

BASE = "https://weebcentral.com"
USER_AGENT = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"
)

ULID_RE = re.compile(r"^[0-9A-HJKMNP-TV-Z]{26}$")
_SERIES_RE = re.compile(r'href="https://weebcentral\.com/series/([A-Z0-9]{26})/([^"]+)"')
_CHAPTER_RE = re.compile(
    r'href="/chapters/([A-Z0-9]{26})".*?<span class="">([^<]+)</span>', re.S
)
_IMG_RE = re.compile(r'src="(https?://[^"]+/manga/[^"]+)"')
_OG_RE = "property=\"og:{}\" content=\"([^\"]*)\""
_NUM_RE = re.compile(r"^(?:Chapter|Episode)\s+([\d.]+)$", re.I)


def parse_chapter_name(name: str) -> tuple[str | None, str]:
    """"Chapter 410" -> ("410", ""); anything else keeps the text as title."""
    name = name.strip()
    m = _NUM_RE.match(name)
    if m:
        return m.group(1), ""
    return None, name


class WeebCentral:
    name = "weebcentral"

    def __init__(self, min_interval: float = 0.5):
        self._client = httpx.Client(
            headers={"User-Agent": USER_AGENT, "Referer": BASE + "/"},
            timeout=30.0,
            follow_redirects=True,
        )
        self._min_interval = min_interval
        self._last_request = 0.0

    @staticmethod
    def is_id(s: str) -> bool:
        return bool(ULID_RE.match(s))

    def close(self) -> None:
        self._client.close()

    def __enter__(self) -> "WeebCentral":
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def _get(
        self,
        url: str,
        params: dict[str, Any] | None = None,
        throttle: bool = True,
    ) -> httpx.Response:
        for attempt in range(6):
            if throttle:
                wait = self._min_interval - (time.monotonic() - self._last_request)
                if wait > 0:
                    time.sleep(wait)
                self._last_request = time.monotonic()
            try:
                resp = self._client.get(url, params=params)
            except httpx.TransportError:
                time.sleep(min(2**attempt, 30))
                continue
            if resp.status_code == 429 or resp.status_code >= 500:
                retry = resp.headers.get("Retry-After")
                time.sleep(min(float(retry) if retry else float(2**attempt), 90))
                continue
            if resp.is_error:
                raise SourceError(f"GET {url}: HTTP {resp.status_code}")
            return resp
        raise SourceError(f"GET {url}: gave up after repeated errors")

    def search(
        self, title: str, limit: int = 10, ratings: list[str] | None = None
    ) -> list[dict[str, Any]]:
        html = self._get(
            f"{BASE}/search/data",
            {
                "author": "",
                "text": title,
                "sort": "Best Match",
                "order": "Ascending",
                "official": "Any",
                "display_mode": "Full Display",
            },
        ).text
        seen: dict[str, str] = {}
        for sid, slug in _SERIES_RE.findall(html):
            seen.setdefault(sid, slug)
        out = []
        for sid, slug in list(seen.items())[:limit]:
            out.append(
                {
                    "id": sid,
                    "title": slug.replace("-", " "),
                    "year": None,
                    "status": None,
                    "content_rating": None,
                    "description": "",
                    "cover_url": f"https://temp.compsci88.com/cover/fallback/{sid}.jpg",
                }
            )
        return out

    def manga(self, manga_id: str) -> dict[str, Any]:
        html = self._get(f"{BASE}/series/{manga_id}").text

        def og(field: str) -> str:
            m = re.search(_OG_RE.format(field), html)
            return m.group(1) if m else ""

        title = og("title").removesuffix(" | Weeb Central").strip()
        return {
            "id": manga_id,
            "title": title or manga_id,
            "year": None,
            "status": None,
            "content_rating": None,
            "description": og("description"),
            "cover_url": og("image") or f"https://temp.compsci88.com/cover/fallback/{manga_id}.jpg",
        }

    def chapters(self, manga_id: str, lang: str = "en") -> list[dict[str, Any]]:
        if lang != "en":
            raise SourceError("weebcentral only hosts English chapters")
        html = self._get(f"{BASE}/series/{manga_id}/full-chapter-list").text
        out = []
        for cid, name in _CHAPTER_RE.findall(html):
            number, title = parse_chapter_name(name)
            out.append(
                {
                    "id": cid,
                    "number": number,
                    "title": title,
                    "volume": None,
                    "pages": 0,  # unknown until page_urls()
                    "external": False,
                    "group": None,
                }
            )
        out.sort(key=lambda c: chapter_sort_key(c["number"]))
        return out

    def page_urls(self, chapter_id: str, data_saver: bool = False) -> list[str]:
        html = self._get(
            f"{BASE}/chapters/{chapter_id}/images",
            {"is_prev": "False", "current_page": "1", "reading_style": "long_strip"},
        ).text
        urls = _IMG_RE.findall(html)
        if not urls:
            raise SourceError(f"chapter {chapter_id}: no images found")
        return urls

    def fetch_bytes(self, url: str) -> bytes:
        # image CDN: no global throttle, the worker pool paces itself
        return self._get(url, throttle=False).content
