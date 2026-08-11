import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: LibraryStore

    var body: some View {
        LibraryView()
        #if DEBUG
            .overlay { DebugAutoOpen() }
        #endif
    }
}

#if DEBUG
/// Verification hook: `MV_OPEN=detail:<slug>` or `reader:<slug>:<chIdx>:<page>`
/// as a launch environment variable auto-presents that screen for screenshots.
/// Compiled out of Release builds.
private struct DebugAutoOpen: View {
    @EnvironmentObject var store: LibraryStore
    @State private var detail: Manifest?
    @State private var readerBox: ReaderBox?
    @State private var handled = false

    var body: some View {
        Color.clear
            .onChange(of: store.manga.count) { _, _ in handle() }
            .onAppear { handle() }
            .sheet(item: $detail) { m in
                NavigationStack { MangaDetailView(manga: m).environmentObject(store) }
            }
            .fullScreenCover(item: $readerBox) { box in
                ReaderView(manga: box.manga, target: box.target).environmentObject(store)
            }
    }

    private func handle() {
        maybeDownload()
        guard !handled,
              let spec = ProcessInfo.processInfo.environment["MV_OPEN"],
              !store.manga.isEmpty else { return }
        let parts = spec.split(separator: ":").map(String.init)
        guard parts.count >= 2, let m = store.manga.first(where: { $0.slug == parts[1] })
        else { return }
        handled = true
        if parts[0] == "reader" {
            let ch = parts.count > 2 ? Int(parts[2]) ?? 0 : 0
            let pg = parts.count > 3 ? Int(parts[3]) ?? 0 : 0
            readerBox = ReaderBox(manga: m, target: ReaderTarget(chapterIndex: ch, page: pg))
        } else {
            detail = m
        }
    }
}

private struct ReaderBox: Identifiable {
    let id = UUID()
    let manga: Manifest
    let target: ReaderTarget
}

/// `MV_DOWNLOAD=source|query|chapters` searches then downloads the first
/// result — used to exercise the native download path headlessly.
@MainActor private var didDownload = false
extension DebugAutoOpen {
    func maybeDownload() {
        guard !didDownload,
              let spec = ProcessInfo.processInfo.environment["MV_DOWNLOAD"] else { return }
        didDownload = true
        let parts = spec.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return }
        let source = parts[0], query = parts[1]
        let chapters = parts.count > 2 ? parts[2] : nil
        Downloader.shared.libraryRoot = store.root
        Downloader.shared.onLibraryChanged = { Task { @MainActor in store.reload() } }
        Task {
            if let first = try? await Sources.make(source).search(query).first {
                Downloader.shared.enqueue(source: source, result: first, chapters: chapters)
            }
        }
    }
}
#endif
