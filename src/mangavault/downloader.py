"""Download a manga (or a chapter selection) into the library."""

from __future__ import annotations

import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any, Callable

from .library import chapter_dirname, load_manifest, save_manifest, slugify
from .mangadex import MangaDex, MangaDexError, chapter_sort_key

# The at-home endpoint (one call per chapter) is the most rate-limited part
# of the MangaDex API; stay well under the ~40/min ceiling.
AT_HOME_INTERVAL = 2.0
PAGE_WORKERS = 4


def _log(msg: str) -> None:
    print(msg, flush=True)


def _download_page(dex: MangaDex, url: str, dest: Path) -> None:
    if dest.exists() and dest.stat().st_size > 0:
        return
    data = dex.fetch_bytes(url)
    tmp = dest.with_suffix(dest.suffix + ".part")
    tmp.write_bytes(data)
    tmp.replace(dest)


def _chapter_complete(ch_dir: Path, expected_pages: int) -> bool:
    if not ch_dir.is_dir():
        return False
    files = [p for p in ch_dir.iterdir() if p.is_file() and not p.name.endswith(".part")]
    return expected_pages > 0 and len(files) >= expected_pages


def download_manga(
    dex: MangaDex,
    manga: dict[str, Any],
    chapters: list[dict[str, Any]],
    root: Path,
    select: Callable[[str | None], bool],
    data_saver: bool = False,
    log: Callable[[str], None] = _log,
) -> dict[str, Any]:
    slug = slugify(manga["title"])
    manga_dir = root / slug
    manga_dir.mkdir(parents=True, exist_ok=True)

    manifest = load_manifest(manga_dir) or {"slug": slug, "chapters": []}
    manifest["source"] = getattr(dex, "name", "mangadex")
    manifest.update(
        {
            "id": manga["id"],
            "title": manga["title"],
            "description": manga.get("description", ""),
            "status": manga.get("status"),
            "year": manga.get("year"),
        }
    )

    cover_path = manga_dir / "cover.jpg"
    if manga.get("cover_url") and not cover_path.exists():
        try:
            cover_path.write_bytes(dex.fetch_bytes(manga["cover_url"]))
            log(f"  cover -> {cover_path.name}")
        except MangaDexError as e:
            log(f"  cover download failed ({e}); continuing without it")
    if cover_path.exists():
        manifest["cover"] = "cover.jpg"

    wanted = [ch for ch in chapters if select(ch["number"])]
    downloadable = [ch for ch in wanted if not ch["external"]]
    skipped_external = len(wanted) - len(downloadable)
    if skipped_external:
        log(
            f"  note: {skipped_external} chapter(s) are external "
            "(official-publisher links) and cannot be downloaded"
        )

    existing = {ch["dir"]: ch for ch in manifest.get("chapters", [])}
    done = failed = skipped = 0

    for i, ch in enumerate(downloadable, 1):
        label = f"Ch. {ch['number']}" if ch["number"] is not None else (ch["title"] or "Oneshot")
        ch_dir_name = chapter_dirname(ch["number"], ch["id"])
        ch_dir = manga_dir / ch_dir_name

        prev = existing.get(ch_dir_name)
        if prev and _chapter_complete(ch_dir, prev.get("pages", 0)):
            skipped += 1
            continue

        log(f"  [{i}/{len(downloadable)}] {label} ({ch['pages'] or '?'} pages) ...")
        try:
            urls = dex.page_urls(ch["id"], data_saver=data_saver)
        except MangaDexError as e:
            log(f"    failed to resolve pages: {e}")
            failed += 1
            continue

        ch_dir.mkdir(parents=True, exist_ok=True)
        files: list[str] = []
        try:
            with ThreadPoolExecutor(max_workers=PAGE_WORKERS) as pool:
                futures = []
                for page_no, url in enumerate(urls, 1):
                    ext = url.rsplit(".", 1)[-1].split("?")[0] or "jpg"
                    name = f"{page_no:03d}.{ext}"
                    files.append(name)
                    futures.append(
                        pool.submit(_download_page, dex, url, ch_dir / name)
                    )
                for fut in futures:
                    fut.result()
        except MangaDexError as e:
            log(f"    failed: {e}")
            failed += 1
            continue

        existing[ch_dir_name] = {
            "id": ch["id"],
            "number": ch["number"],
            "title": ch["title"],
            "volume": ch["volume"],
            "group": ch["group"],
            "pages": len(files),
            "dir": ch_dir_name,
            "files": files,
        }
        manifest["chapters"] = sorted(
            existing.values(), key=lambda c: chapter_sort_key(c["number"])
        )
        save_manifest(manga_dir, manifest)
        done += 1
        time.sleep(AT_HOME_INTERVAL)

    manifest["chapters"] = sorted(
        existing.values(), key=lambda c: chapter_sort_key(c["number"])
    )
    save_manifest(manga_dir, manifest)
    log(
        f"  done: {done} downloaded, {skipped} already present, {failed} failed "
        f"-> {manga_dir}"
    )
    if failed:
        log("  re-run the same command to retry failed chapters", )
    return manifest
