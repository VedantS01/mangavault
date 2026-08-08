"""Library layout and manifests.

Library root (default ~/MangaVault, override with --library or $MANGAVAULT_DIR):

    <root>/<slug>/manifest.json
    <root>/<slug>/cover.jpg
    <root>/<slug>/ch-0001/001.jpg ...
"""

from __future__ import annotations

import json
import os
import re
import unicodedata
from pathlib import Path
from typing import Any, Callable

from .mangadex import chapter_sort_key

MANIFEST = "manifest.json"


def default_root() -> Path:
    env = os.environ.get("MANGAVAULT_DIR")
    return Path(env).expanduser() if env else Path.home() / "MangaVault"


def slugify(title: str) -> str:
    norm = unicodedata.normalize("NFKD", title).encode("ascii", "ignore").decode()
    slug = re.sub(r"[^a-z0-9]+", "-", norm.lower()).strip("-")
    return slug or "untitled"


def chapter_dirname(number: str | None, chapter_id: str) -> str:
    if number is None:
        return f"oneshot-{chapter_id[:8]}"
    key = chapter_sort_key(number)
    whole = int(key)
    frac = key - whole
    if frac:
        return f"ch-{whole:04d}.{str(number).split('.', 1)[1]}"
    return f"ch-{whole:04d}"


def load_manifest(manga_dir: Path) -> dict[str, Any] | None:
    path = manga_dir / MANIFEST
    if not path.is_file():
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None


def save_manifest(manga_dir: Path, manifest: dict[str, Any]) -> None:
    manga_dir.mkdir(parents=True, exist_ok=True)
    tmp = manga_dir / (MANIFEST + ".tmp")
    tmp.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(manga_dir / MANIFEST)


def scan_library(root: Path) -> list[dict[str, Any]]:
    """Index of every manga in the library, sorted by title."""
    out = []
    if not root.is_dir():
        return out
    for child in sorted(root.iterdir()):
        if not child.is_dir():
            continue
        manifest = load_manifest(child)
        if manifest:
            out.append(manifest)
    out.sort(key=lambda m: m.get("title", "").lower())
    return out


def parse_chapter_selection(spec: str | None) -> Callable[[str | None], bool]:
    """Turn "1-20,25,30.5" into a predicate over chapter-number strings.

    No spec (or empty) selects everything, including oneshots; an explicit
    spec never matches oneshots (they have no number).
    """
    if not spec or not spec.strip():
        return lambda _n: True
    ranges: list[tuple[float, float]] = []
    for part in spec.split(","):
        part = part.strip()
        if not part:
            continue
        if "-" in part:
            lo_s, hi_s = part.split("-", 1)
            lo, hi = float(lo_s), float(hi_s)
        else:
            lo = hi = float(part)
        if lo > hi:
            lo, hi = hi, lo
        ranges.append((lo, hi))

    def predicate(number: str | None) -> bool:
        if number is None:
            return False
        try:
            val = float(number)
        except ValueError:
            return False
        return any(lo <= val <= hi for lo, hi in ranges)

    return predicate
