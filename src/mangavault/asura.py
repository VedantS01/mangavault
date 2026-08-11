"""Asura Scans source (manhwa) — server-rendered HTML, plain-HTTP scrapable.

Search is client-side-filtered (the site returns a broad browse list), so we
match query tokens against the slug. Chapter page counts are unknown until the
chapter page is fetched, so `chapters()` reports pages=0.
"""

from __future__ import annotations

import re
from typing import Any

import httpx

from .mangadex import MangaDexError as SourceError
from .mangadex import chapter_sort_key

BASE = "https://asurascans.com"
USER_AGENT = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"
)

# /comics/<slug>-<hexhash> ; the hash suffix is a build tag, kept as part of id.
_SLUG_RE = re.compile(r"/comics/([a-z0-9-]+-[0-9a-f]{6,10})")
_OG_RE = "property=\"og:{}\" content=\"([^\"]*)\""
# id looks like a slug with a trailing hex hash and no spaces
_ID_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*-[0-9a-f]{6,10}$")


def _chapter_re(slug: str) -> re.Pattern[str]:
    return re.compile(re.escape(slug) + r"/chapter/([0-9]+(?:\.[0-9]+)?)")


def _title_from_slug(slug: str) -> str:
    # drop the trailing -<hexhash> and title-case the rest
    base = re.sub(r"-[0-9a-f]{6,10}$", "", slug)
    return base.replace("-", " ").title()


class Asura:
    name = "asura"

    def __init__(self, min_interval: float = 0.5):
        self._client = httpx.Client(
            headers={"User-Agent": USER_AGENT, "Referer": BASE + "/"},
            timeout=30.0,
            follow_redirects=True,
        )

    @staticmethod
    def is_id(s: str) -> bool:
        return bool(_ID_RE.match(s))

    def close(self) -> None:
        self._client.close()

    def __enter__(self) -> "Asura":
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def _get(self, url: str, params: dict[str, Any] | None = None) -> httpx.Response:
        for attempt in range(6):
            try:
                resp = self._client.get(url, params=params)
            except httpx.TransportError:
                import time

                time.sleep(min(2**attempt, 30))
                continue
            if resp.status_code == 429 or resp.status_code >= 500:
                import time

                time.sleep(min(float(2**attempt), 60))
                continue
            if resp.is_error:
                raise SourceError(f"GET {url}: HTTP {resp.status_code}")
            return resp
        raise SourceError(f"GET {url}: gave up after repeated errors")

    def search(
        self, title: str, limit: int = 10, ratings: list[str] | None = None
    ) -> list[dict[str, Any]]:
        html = self._get(f"{BASE}/comics", {"page": 1, "name": title}).text
        tokens = [t for t in re.split(r"\s+", title.lower()) if t]
        seen: list[str] = []
        for slug in _SLUG_RE.findall(html):
            if slug not in seen:
                seen.append(slug)
        # rank slugs by how many query tokens they contain
        scored = []
        for slug in seen:
            hits = sum(1 for t in tokens if t in slug)
            if hits or not tokens:
                scored.append((hits, slug))
        scored.sort(key=lambda x: -x[0])
        out = []
        for _hits, slug in scored[:limit]:
            out.append(
                {
                    "id": slug,
                    "title": _title_from_slug(slug),
                    "year": None,
                    "status": None,
                    "content_rating": None,
                    "description": "",
                    "cover_url": None,
                }
            )
        return out

    def manga(self, manga_id: str) -> dict[str, Any]:
        html = self._get(f"{BASE}/comics/{manga_id}").text

        def og(field: str) -> str:
            m = re.search(_OG_RE.format(field), html)
            return m.group(1) if m else ""

        title = og("title").removesuffix(" | Asura Scans").strip()
        return {
            "id": manga_id,
            "title": title or _title_from_slug(manga_id),
            "year": None,
            "status": None,
            "content_rating": None,
            "description": og("description"),
            "cover_url": og("image") or None,
        }

    def chapters(self, manga_id: str, lang: str = "en") -> list[dict[str, Any]]:
        if lang != "en":
            raise SourceError("asura only hosts English chapters")
        html = self._get(f"{BASE}/comics/{manga_id}").text
        seen: dict[str, dict[str, Any]] = {}
        for num in _chapter_re(manga_id).findall(html):
            if num in seen:
                continue
            seen[num] = {
                "id": f"{manga_id}/chapter/{num}",
                "number": num,
                "title": "",
                "volume": None,
                "pages": 0,
                "external": False,
                "group": "Asura Scans",
            }
        return sorted(seen.values(), key=lambda c: chapter_sort_key(c["number"]))

    def page_urls(self, chapter_id: str, data_saver: bool = False) -> list[str]:
        html = self._get(f"{BASE}/comics/{chapter_id}").text
        img_re = re.compile(
            r'(https://[a-z0-9.]*asura[a-z0-9.]*/asura-images/chapters/[^"\\\s]+?'
            r'\.(?:webp|jpg|jpeg|png))'
        )
        urls: list[str] = []
        for u in img_re.findall(html):
            if u not in urls:
                urls.append(u)
        if not urls:
            raise SourceError(f"chapter {chapter_id}: no images found")
        return urls

    def fetch_bytes(self, url: str) -> bytes:
        return self._get(url).content
