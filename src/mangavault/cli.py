"""MangaVault CLI: search, download, list, serve."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from .downloader import download_manga
from .library import default_root, parse_chapter_selection, scan_library
from .asura import Asura
from .mangadex import ALL_RATINGS, DEFAULT_RATINGS, MangaDex, MangaDexError
from .weebcentral import WeebCentral

SOURCES = {"mangadex": MangaDex, "weebcentral": WeebCentral, "asura": Asura}


def open_source(args: argparse.Namespace):
    return SOURCES[args.source]()


def _ratings(args: argparse.Namespace) -> list[str]:
    return ALL_RATINGS if getattr(args, "nsfw", False) else DEFAULT_RATINGS


def cmd_search(args: argparse.Namespace) -> int:
    with open_source(args) as dex:
        results = dex.search(args.query, limit=args.limit, ratings=_ratings(args))
    if not results:
        print("no results")
        return 1
    for m in results:
        year = m["year"] or "----"
        print(f"{m['id']}  {year}  {m['status'] or '?':<9}  {m['title']}")
    print(
        f"\ndownload with: mangavault download --source {args.source} <id>"
        "   (or a title query)"
    )
    return 0


def cmd_download(args: argparse.Namespace) -> int:
    root = args.library
    select = parse_chapter_selection(args.chapters)
    with open_source(args) as dex:
        if dex.is_id(args.target):
            manga = dex.manga(args.target)
        else:
            results = dex.search(args.target, limit=5, ratings=_ratings(args))
            if not results:
                print(f"no {args.source} match for {args.target!r}")
                return 1
            manga = dex.manga(results[0]["id"])
            print(f"matched: {manga['title']} ({manga['id']})")
        print(f"fetching chapter list ({args.lang}) ...")
        chapters = dex.chapters(manga["id"], lang=args.lang)
        if not chapters:
            print(f"no {args.lang} chapters found for {manga['title']!r}")
            return 1
        print(f"{manga['title']}: {len(chapters)} chapters listed")
        download_manga(dex, manga, chapters, root, select, data_saver=args.data_saver)
    print(f"\nread it with: mangavault serve --library {root}")
    return 0


def cmd_list(args: argparse.Namespace) -> int:
    entries = scan_library(args.library)
    if not entries:
        print(f"library at {args.library} is empty")
        return 0
    for m in entries:
        n = len(m.get("chapters", []))
        print(f"{m['slug']:<32} {n:>4} chapters   {m['title']}")
    return 0


def cmd_pack(args: argparse.Namespace) -> int:
    from .pack import pack_manga

    out = pack_manga(args.library, args.slug, args.output, args.chapters)
    print(f"packed -> {out} ({out.stat().st_size / 1e6:.0f} MB)")
    print("send it to the target device, open the web reader there, 'import pack'")
    return 0


def cmd_narrate(args: argparse.Namespace) -> int:
    from .narrator import Gemini, NarrationError, api_key, narrate_manga

    try:
        narrate_manga(
            args.library,
            args.slug,
            chapters_spec=args.chapters,
            tts_engine=args.tts,
            direction=args.direction,
            vision_model=args.model,
            tts_model=args.tts_model,
            rpm=args.rpm,
            include_sfx=args.include_sfx,
        )
    except NarrationError as e:
        print(f"error: {e}", file=sys.stderr)
        if "404" in str(e) and "tts" in str(e).lower():
            try:
                models = Gemini(api_key()).list_tts_models()
            except NarrationError:
                models = []
            if models:
                print("available TTS models for your key:", file=sys.stderr)
                for m in models:
                    print(f"  --tts-model {m}", file=sys.stderr)
        return 1
    return 0


def cmd_serve(args: argparse.Namespace) -> int:
    from .server import serve

    serve(
        args.library,
        port=args.port,
        open_browser=not args.no_browser,
        host=args.host,
    )
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="mangavault",
        description="Download manga to a local library and read it offline, ad-free.",
    )
    parser.add_argument(
        "--library",
        type=Path,
        default=default_root(),
        help="library directory (default: ~/MangaVault or $MANGAVAULT_DIR)",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("search", help="search a source for manga")
    p.add_argument("query")
    p.add_argument("--source", choices=SOURCES, default="mangadex")
    p.add_argument("--limit", type=int, default=10)
    p.add_argument("--nsfw", action="store_true", help="include all content ratings")
    p.set_defaults(func=cmd_search)

    p = sub.add_parser("download", help="download a manga (id or title query)")
    p.add_argument("target", help="source id or a title to search")
    p.add_argument("--source", choices=SOURCES, default="mangadex")
    p.add_argument("--chapters", help='selection like "1-20,25,30.5" (default: all)')
    p.add_argument("--lang", default="en", help="translated language (default: en)")
    p.add_argument(
        "--data-saver", action="store_true", help="smaller images, faster download"
    )
    p.add_argument("--nsfw", action="store_true", help="include all content ratings")
    p.set_defaults(func=cmd_download)

    p = sub.add_parser("list", help="show the local library")
    p.set_defaults(func=cmd_list)

    p = sub.add_parser("pack", help="pack a manga into a .zip for the web reader")
    p.add_argument("slug", help="library folder name (see: mangavault list)")
    p.add_argument("--chapters", help='selection like "1-50" (default: all downloaded)')
    p.add_argument("-o", "--output", type=Path, help="output zip path")
    p.set_defaults(func=cmd_pack)

    p = sub.add_parser(
        "narrate", help="build voice narration (transcript + TTS) for a manga"
    )
    p.add_argument("slug", help="library folder name (see: mangavault list)")
    p.add_argument("--chapters", help='selection like "1-5" (default: all downloaded)')
    p.add_argument(
        "--tts",
        choices=["gemini", "none"],
        default="gemini",
        help="voice engine: gemini bakes audio clips; none = transcript only "
        "(reader falls back to browser speech)",
    )
    p.add_argument(
        "--direction",
        choices=["rtl", "ttb"],
        default="rtl",
        help="reading order: rtl = manga (right-to-left panels), "
        "ttb = webtoon/manhwa (top-to-bottom)",
    )
    from .narrator import DEFAULT_TTS_MODEL, DEFAULT_VISION_MODEL

    p.add_argument("--model", default=DEFAULT_VISION_MODEL, help="vision model")
    p.add_argument("--tts-model", default=DEFAULT_TTS_MODEL, help="TTS model")
    p.add_argument("--rpm", type=float, default=8.0, help="max Gemini requests/min")
    p.add_argument(
        "--include-sfx", action="store_true", help="also voice sound effects"
    )
    p.set_defaults(func=cmd_narrate)

    p = sub.add_parser("serve", help="open the offline reader")
    p.add_argument("--port", type=int, default=8787)
    p.add_argument(
        "--host",
        default="127.0.0.1",
        help="bind address; use 0.0.0.0 to read from your phone on the same wifi",
    )
    p.add_argument("--no-browser", action="store_true")
    p.set_defaults(func=cmd_serve)

    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except MangaDexError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("\ninterrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
