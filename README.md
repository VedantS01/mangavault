# MangaVault

Download manga once, read it forever — offline, in a clean local reader.
No ad-ridden aggregator sites, no redirects, no tracking.

- **Sources** (pluggable, `--source`):
  - `mangadex` (default) — the official [MangaDex API](https://api.mangadex.org/docs/),
    a public JSON API, no key, no HTML scraping. Catalog caveat: series
    licensed in English often have most English chapters delisted.
  - `weebcentral` — full English catalogs for series MangaDex has delisted
    (this is how Ao Ashi's 411 chapters were fetched).

  Downloads are rate-limited, resumable, and re-runnable.
- **Library**: plain files on disk (`~/MangaVault/<manga>/ch-0001/001.jpg`
  plus a `manifest.json`) — greppable, backupable, yours.
- **Reader**: `mangavault serve` opens a dark, keyboard-driven web reader
  on localhost. Works fully offline once downloaded.
- **Hosted reader**: the same viewer is deployed at
  **<https://vedants01.github.io/mangavault/>** — open it anywhere, point
  it at a local MangaVault folder, and read entirely in your browser.
  Files never leave your machine; the page has no server and this repo
  contains **no manga content**, only code.

## Install

```sh
uv tool install .        # from a clone of this repo
# or run in place:
uv run mangavault --help
```

## Use

```sh
mangavault search "ao ashi"                        # find the series (prints IDs)
mangavault search "ao ashi" --source weebcentral   # search the other source
mangavault download "ao ashi" --source weebcentral # download every chapter
mangavault download <id> --chapters 1-50 --data-saver
mangavault list                                    # what's in the library
mangavault serve                                   # open the reader (http://127.0.0.1:8787)
```

Library location: `~/MangaVault` by default; override with
`--library <dir>` or `$MANGAVAULT_DIR`.

Re-running a download is safe — completed chapters are skipped, failed
ones retried.

## Reader

| Key | Action |
| --- | --- |
| `←` `→` `space` | prev / next page (direction-aware) |
| `[` `]` | prev / next chapter |
| `m` | view mode: fit page → fit width → long strip (webtoons) |
| `d` | toggle RTL reading direction |
| `f` | fullscreen |
| `?` | shortcut help |

Tap the left/right thirds of the page to turn; tap the center to hide the
toolbar. Reading progress (per-chapter read marks + resume position) is
stored in the browser's localStorage.

## Development

```sh
uv sync
uv run pytest -q
```

Layout: `mangadex.py` / `weebcentral.py` (source clients with a shared
interface: `search / manga / chapters / page_urls / fetch_bytes`) ·
`downloader.py` · `library.py` (on-disk layout + manifests) ·
`server.py` (stdlib HTTP server) · `viewer/index.html` (the whole reader
UI, self-contained) · `cli.py`. Adding a source = one new module with
that interface plus a `SOURCES` entry in `cli.py`.

## Notes

- Chapters hosted off-MangaDex (official publisher links) can't be
  downloaded; the CLI reports how many were skipped.
- Please keep the polite rate limits as-is; MangaDex is free and this
  tool is for personal offline reading.
- **Content policy**: downloaded manga is copyrighted; keep your library
  local. Don't commit page images to a fork or serve them publicly —
  that's redistribution (and GitHub will DMCA it). The Pages deployment
  intentionally ships only the reader, never content.
- GitHub Pages deploys from `.github/workflows/pages.yml` (tests must
  pass first).
