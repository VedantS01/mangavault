# MangaVault — native iOS app

A native SwiftUI reader for your MangaVault library: library grid, paged /
long-strip reader with RTL, on-device narration, pack import, and native
search & download. Reads the same on-disk library format as the CLI, stored
in the app's Documents directory (persistent — not subject to the web app's
browser-storage eviction).

## Build & run

The Xcode project is generated from `project.yml` with
[XcodeGen](https://github.com/yonatanmn/XcodeGen) (already installed via
`brew install xcodegen`):

```sh
cd ios
xcodegen generate
open MangaVault.xcodeproj
```

In Xcode: select the **MangaVault** scheme, pick a simulator or your device,
and Run. For a physical device, set your team under *Signing & Capabilities*
(automatic signing; the bundle id is `com.vedantsaboo.mangavault` — change it
if it collides).

Command-line build for the simulator:

```sh
xcodebuild -project MangaVault.xcodeproj -scheme MangaVault \
  -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17' \
  build CODE_SIGNING_ALLOWED=NO
```

## Getting manga onto the phone

Three ways, same as the web app:

1. **In-app search & download** — the magnifying-glass button searches
   WeebCentral / MangaDex and downloads straight into the app's storage.
2. **Import a pack** — `mangavault pack <slug>` on your Mac, AirDrop the
   `.zip` to the phone, then the import button (or Share → MangaVault).
3. **Bundled narration** — any `narration/` transcripts and voice clips in a
   pack are imported too and play via the 🔊 button.

## Layout

- `MangaVault/App.swift` — app entry + theme
- `Models.swift` — Codable manifest / chapter / narration (matches CLI JSON)
- `LibraryStore.swift` — on-disk library + reading progress
- `Views/` — `LibraryView`, `MangaDetailView`, `ReaderView`, `SearchView`
- `Narration/Narrator.swift` — AVSpeech + baked-clip playback in reading order
- `Sources/` — `MangaDexClient`, `WeebCentralClient`, `Downloader`
- `Util/Zip.swift`, `Util/PackImporter.swift` — pack (.zip) import

Debug-only launch hooks (`MV_OPEN`, `MV_NARRATE`, `MV_DOWNLOAD`; compiled out
of Release) drive screens headlessly for verification — see `RootView.swift`.
