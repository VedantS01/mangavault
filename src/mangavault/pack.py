"""Pack a downloaded manga into a .zip the web reader can import.

Layout inside the zip mirrors the library: <slug>/manifest.json,
<slug>/cover.jpg, <slug>/ch-0001/001.png ... ZIP_STORED (images don't
compress), so the browser importer can slice pages lazily.
"""

from __future__ import annotations

import json
import zipfile
from pathlib import Path

from .library import load_manifest, parse_chapter_selection

ZIP64_LIMIT = 4 * 1024**3


def pack_manga(
    root: Path, slug: str, out: Path | None = None, chapters_spec: str | None = None
) -> Path:
    manga_dir = root / slug
    manifest = load_manifest(manga_dir)
    if not manifest:
        raise SystemExit(f"no manga {slug!r} in {root} (see: mangavault list)")
    select = parse_chapter_selection(chapters_spec)
    chapters = [ch for ch in manifest.get("chapters", []) if select(ch["number"])]
    if not chapters:
        raise SystemExit("selection matches no downloaded chapters")

    out = out or Path(f"{slug}.mangavault.zip")
    pruned = dict(manifest, chapters=chapters)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
        z.writestr(f"{slug}/manifest.json", json.dumps(pruned, ensure_ascii=False))
        cover = manifest.get("cover")
        if cover and (manga_dir / cover).is_file():
            z.write(manga_dir / cover, f"{slug}/{cover}")
        for ch in chapters:
            for name in ch["files"]:
                page = manga_dir / ch["dir"] / name
                if page.is_file():
                    z.write(page, f"{slug}/{ch['dir']}/{name}")
        # narration (transcripts + voice clips), when present
        narr_dir = manga_dir / "narration"
        for ch in chapters:
            j = narr_dir / f"{ch['dir']}.json"
            if j.is_file():
                z.write(j, f"{slug}/narration/{j.name}")
            clip_dir = narr_dir / ch["dir"]
            if clip_dir.is_dir():
                for clip in sorted(clip_dir.iterdir()):
                    if clip.is_file():
                        z.write(clip, f"{slug}/narration/{ch['dir']}/{clip.name}")

    if out.stat().st_size >= ZIP64_LIMIT:
        print(
            "warning: pack exceeds 4GB (zip64) — the web importer can't read it; "
            'split with --chapters, e.g. "1-200" and "201-400"'
        )
    return out
