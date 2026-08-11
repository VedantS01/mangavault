# MangaVault

Download manga once, read it forever — offline, in a clean local reader.
No ad-ridden aggregator sites, no redirects, no tracking.

- **Sources** (pluggable, `--source`):
  - `mangadex` (default) — the official [MangaDex API](https://api.mangadex.org/docs/),
    a public JSON API, no key, no HTML scraping. Catalog caveat: series
    licensed in English often have most English chapters delisted.
  - `weebcentral` — full English catalogs for series MangaDex has delisted
    (this is how Ao Ashi's 411 chapters were fetched).
  - `asura` — [Asura Scans](https://asurascans.com), a large manhwa
    scanlator (leveling / tower / regression genre). Server-rendered, so
    it scrapes cleanly over plain HTTP; pages are `.webp`, read best in
    long-strip mode.

  Downloads are rate-limited, resumable, and re-runnable. Adding a source
  is one module implementing `search / manga / chapters / page_urls /
  fetch_bytes` plus a `SOURCES` entry in `cli.py`. Sources that sit behind
  a Cloudflare bot-challenge (Comick's chapter API, the Manganato family)
  or that render content only via JavaScript (Bato) aren't included —
  they'd need a headless-browser/solver layer.
- **Library**: plain files on disk (`~/MangaVault/<manga>/ch-0001/001.jpg`
  plus a `manifest.json`) — greppable, backupable, yours.
- **Reader**: `mangavault serve` opens a dark, keyboard-driven web reader
  on localhost. Works fully offline once downloaded.
- **Hosted reader / installable app**: the same viewer is deployed at
  **<https://vedants01.github.io/mangavault/>** — a static PWA with no
  server. On iPhone/iPad/Android, open it and **Add to Home Screen** to
  install it as a full-screen app (offline launch, home-screen icon).
  Import a `.zip` pack (made with `mangavault pack`) and it's stored in
  that device's persistent browser storage (IndexedDB) for offline
  reading, or browse a local library folder directly. Files never leave
  the device; this repo contains **no manga content**, only code.
- **Search & download in the browser**: run `mangavault serve` and the
  reader gets a **Get manga** screen — search sources and download into
  the library from any browser (desktop, or a phone on the same wifi via
  `--host 0.0.0.0`), no terminal needed. The static Pages build stays
  read-only (no download endpoint) by design.
- **Native iOS app** (`ios/`): a SwiftUI reader with native persistent
  storage (no browser-eviction risk), on-device narration, pack import,
  and in-app search & download. Reads the same on-disk library format.
  See [`ios/README.md`](ios/README.md) to build in Xcode.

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
mangavault serve --host 0.0.0.0                    # …also reachable from your phone (same wifi)
mangavault pack ao-ashi --chapters 1-50            # zip for the hosted reader's "import"
```

### Voice narration

```sh
export GEMINI_API_KEY=...                 # free key: aistudio.google.com/apikey
mangavault narrate ao-ashi --chapters 1-5           # transcript + baked voice clips
mangavault narrate solo-leveling --direction ttb    # webtoons read top-to-bottom
mangavault narrate ao-ashi --tts none               # transcript only (browser voices)
```

Each page goes through Gemini vision to produce a reading-order
transcript (panels right-to-left then top-to-bottom for manga; bubbles
ordered within each panel) with speaker, bubble type, and tone. With
`--tts gemini` every line is rendered to an audio clip — one stable
voice per character, delivery driven by the detected tone — stored
under `<manga>/narration/`. Both phases are resumable; re-run to
continue.

**Free-tier friendly.** The default vision model is
`gemini-flash-lite-latest` — the highest free requests-per-day tier
(~1000/day), so it transcribes the most pages before hitting a wall.
Transcription is one request per page, so a chapter (~15–20 pages) is
nothing, but a whole long series can span the daily cap across several
days — the tool estimates this up front, and when the daily quota is
spent it stops cleanly and tells you to re-run later (progress saved).
TTS has a much smaller free daily cap, so bake voice clips a few
chapters at a time, or use `--tts none` and let the reader narrate with
free, unlimited on-device voices. `--rpm` tunes pacing; `--model` /
`--tts-model` override the models.

In the reader, press **🔊** (or `n`): lines play in reading order with a
subtitle strip, pages turn automatically, and chapters without baked
clips fall back to the browser's best speech voices (per-character
pitch, tone-driven pace). Narration files travel inside `mangavault
pack` zips, so imported manga narrate on your phone too.

### Reading on your phone

Two ways, both private:

1. **Same wifi**: `mangavault serve --host 0.0.0.0`, then open the printed
   `http://<your-mac-ip>:8787` URL on the phone.
2. **Offline on the phone**: `mangavault pack <name>`, send the `.zip` to
   the phone (AirDrop / Drive), open the hosted reader and tap
   *Import manga pack* — it's saved into the browser's persistent storage
   and readable offline from then on. *Remove from device* frees it.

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
