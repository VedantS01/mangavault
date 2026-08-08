"""Minimal client for the official MangaDex public API (no key required).

Only the endpoints MangaVault needs: search, manga lookup, chapter feed,
and page-server resolution. Polite by default: custom User-Agent, a global
minimum interval between requests, and backoff on 429/5xx.
"""

from __future__ import annotations

import re
import time
from typing import Any

import httpx

API = "https://api.mangadex.org"
UPLOADS = "https://uploads.mangadex.org"
USER_AGENT = "MangaVault/0.1 (personal offline reader; github.com/VedantS01)"

ALL_RATINGS = ["safe", "suggestive", "erotica", "pornographic"]
DEFAULT_RATINGS = ["safe", "suggestive"]


class MangaDexError(RuntimeError):
    pass


def _pick_lang(d: dict[str, str], prefer: str = "en") -> str | None:
    if not d:
        return None
    return d.get(prefer) or d.get("ja-ro") or next(iter(d.values()), None)


def _simplify_manga(m: dict[str, Any]) -> dict[str, Any]:
    attrs = m["attributes"]
    title = _pick_lang(attrs.get("title") or {})
    if not title:
        for alt in attrs.get("altTitles") or []:
            title = _pick_lang(alt)
            if title:
                break
    cover_url = None
    for rel in m.get("relationships") or []:
        if rel.get("type") == "cover_art" and rel.get("attributes"):
            fname = rel["attributes"].get("fileName")
            if fname:
                cover_url = f"{UPLOADS}/covers/{m['id']}/{fname}.512.jpg"
            break
    return {
        "id": m["id"],
        "title": title or "(untitled)",
        "year": attrs.get("year"),
        "status": attrs.get("status"),
        "content_rating": attrs.get("contentRating"),
        "description": _pick_lang(attrs.get("description") or {}) or "",
        "cover_url": cover_url,
    }


def dedupe_chapters(chapters: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Collapse duplicate scanlations: keep one downloadable entry per chapter
    number, preferring the first that has pages and is hosted on MangaDex."""
    by_number: dict[str, dict[str, Any]] = {}
    for ch in chapters:
        key = ch["number"] if ch["number"] is not None else f"oneshot:{ch['id']}"
        current = by_number.get(key)
        usable = ch["pages"] > 0 and not ch["external"]
        if current is None:
            by_number[key] = ch
        elif usable and (current["pages"] == 0 or current["external"]):
            by_number[key] = ch
    return sorted(by_number.values(), key=lambda c: chapter_sort_key(c["number"]))


def chapter_sort_key(number: str | None) -> float:
    if number is None:
        return -1.0
    try:
        return float(number)
    except ValueError:
        return -1.0


class MangaDex:
    name = "mangadex"

    UUID_RE = re.compile(
        r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", re.I
    )

    @staticmethod
    def is_id(s: str) -> bool:
        return bool(MangaDex.UUID_RE.match(s))

    def __init__(self, min_interval: float = 0.25):
        self._client = httpx.Client(
            base_url=API,
            headers={"User-Agent": USER_AGENT},
            timeout=30.0,
            follow_redirects=True,
        )
        self._min_interval = min_interval
        self._last_request = 0.0

    def close(self) -> None:
        self._client.close()

    def __enter__(self) -> "MangaDex":
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def _get(self, path: str, params: list[tuple[str, Any]] | None = None) -> dict:
        for attempt in range(6):
            wait = self._min_interval - (time.monotonic() - self._last_request)
            if wait > 0:
                time.sleep(wait)
            self._last_request = time.monotonic()
            try:
                resp = self._client.get(path, params=params)
            except httpx.TransportError:
                time.sleep(min(2**attempt, 30))
                continue
            if resp.status_code == 429:
                retry = resp.headers.get("Retry-After")
                delay = float(retry) if retry else float(2**attempt)
                time.sleep(min(delay, 90))
                continue
            if resp.status_code >= 500:
                time.sleep(min(2**attempt, 30))
                continue
            if resp.is_error:
                raise MangaDexError(
                    f"GET {path}: HTTP {resp.status_code}: {resp.text[:200]}"
                )
            return resp.json()
        raise MangaDexError(f"GET {path}: gave up after repeated 429/5xx/transport errors")

    def search(
        self, title: str, limit: int = 10, ratings: list[str] | None = None
    ) -> list[dict[str, Any]]:
        params: list[tuple[str, Any]] = [
            ("title", title),
            ("limit", limit),
            ("includes[]", "cover_art"),
            ("order[relevance]", "desc"),
        ]
        for r in ratings or DEFAULT_RATINGS:
            params.append(("contentRating[]", r))
        data = self._get("/manga", params)
        return [_simplify_manga(m) for m in data.get("data", [])]

    def manga(self, manga_id: str) -> dict[str, Any]:
        data = self._get(f"/manga/{manga_id}", [("includes[]", "cover_art")])
        return _simplify_manga(data["data"])

    def chapters(self, manga_id: str, lang: str = "en") -> list[dict[str, Any]]:
        """All chapters for a manga in `lang`, deduped and sorted by number."""
        out: list[dict[str, Any]] = []
        offset, limit = 0, 500
        while True:
            params: list[tuple[str, Any]] = [
                ("limit", limit),
                ("offset", offset),
                ("translatedLanguage[]", lang),
                ("order[chapter]", "asc"),
                ("includes[]", "scanlation_group"),
            ]
            for r in ALL_RATINGS:
                params.append(("contentRating[]", r))
            data = self._get(f"/manga/{manga_id}/feed", params)
            for ch in data.get("data", []):
                attrs = ch["attributes"]
                group = None
                for rel in ch.get("relationships") or []:
                    if rel.get("type") == "scanlation_group" and rel.get("attributes"):
                        group = rel["attributes"].get("name")
                        break
                out.append(
                    {
                        "id": ch["id"],
                        "number": attrs.get("chapter"),
                        "title": attrs.get("title") or "",
                        "volume": attrs.get("volume"),
                        "pages": attrs.get("pages") or 0,
                        "external": bool(attrs.get("externalUrl")),
                        "group": group,
                    }
                )
            total = data.get("total", 0)
            offset += limit
            if offset >= total:
                break
        return dedupe_chapters(out)

    def page_urls(self, chapter_id: str, data_saver: bool = False) -> list[str]:
        data = self._get(f"/at-home/server/{chapter_id}")
        base = data["baseUrl"]
        ch = data["chapter"]
        if data_saver:
            return [f"{base}/data-saver/{ch['hash']}/{f}" for f in ch["dataSaver"]]
        return [f"{base}/data/{ch['hash']}/{f}" for f in ch["data"]]

    def fetch_bytes(self, url: str) -> bytes:
        for attempt in range(5):
            try:
                resp = self._client.get(url)
            except httpx.TransportError:
                time.sleep(min(2**attempt, 20))
                continue
            if resp.status_code == 429 or resp.status_code >= 500:
                time.sleep(min(float(2**attempt), 30))
                continue
            if resp.is_error:
                raise MangaDexError(f"GET {url}: HTTP {resp.status_code}")
            return resp.content
        raise MangaDexError(f"GET {url}: gave up after retries")
