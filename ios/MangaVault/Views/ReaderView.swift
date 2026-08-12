import SwiftUI

struct ReaderView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject private var progress = ProgressStore.shared
    @Environment(\.dismiss) private var dismiss
    @StateObject private var narrator = Narrator()

    let manga: Manifest
    @State var target: ReaderTarget

    @State private var pageIndex = 0
    @State private var showUI = true
    @State private var mode = "page"      // page | strip
    @State private var rtl = true
    @State private var pages: [URL] = []
    @State private var loading = false
    @State private var loadError: String?

    private var chapter: Chapter { manga.chapters[target.chapterIndex] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if mode == "strip" {
                stripReader
            } else {
                pagedReader
            }

            if loading {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Fetching chapter…").font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            if let err = loadError {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.slash").font(.largeTitle).foregroundStyle(Theme.muted)
                    Text(err).font(.footnote).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center).padding(.horizontal, 40)
                    Button("Back") { dismiss() }.buttonStyle(.bordered)
                }
            }

            VStack {
                if showUI { topBar.transition(.move(edge: .top).combined(with: .opacity)) }
                Spacer()
                if let line = narrator.currentLine { subtitle(line) }
            }
        }
        .statusBarHidden(!showUI)
        .onAppear(perform: setup)
        .onDisappear {
            narrator.stop(); saveProgress()
            let ch = chapter
            if progress.progress(manga.slug).read.contains(ch.dir) {
                CacheManager.shared.evictIfBacked(manga.slug, ch.dir)
            }
        }
        .onChange(of: pageIndex) { _, newValue in
            saveProgress()
            if narrator.isPlaying { narrator.seek(toPage: newValue + 1) }
        }
    }

    // MARK: paged

    private var pagedReader: some View {
        GeometryReader { geo in
            // TabView's page style gives native swipe paging + a sliding
            // animation. Taps are added via a *simultaneous* spatial tap so
            // they coexist with the swipe instead of blocking it.
            TabView(selection: $pageIndex) {
                ForEach(Array(pages.enumerated()), id: \.offset) { idx, url in
                    ZoomableImage(url: url, contentMode: .fit)
                        .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    let w = geo.size.width
                    let x = value.location.x
                    if x < w * 0.33 { turn(-1) }
                    else if x > w * 0.66 { turn(1) }
                    else { withAnimation { showUI.toggle() } }
                }
            )
        }
        .ignoresSafeArea()
    }

    private func turn(_ dir: Int) {
        // dir: +1 = visually-right tap, -1 = visually-left tap
        let forward = rtl ? (dir < 0) : (dir > 0)
        let next = pageIndex + (forward ? 1 : -1)
        if next < 0 { gotoChapter(target.chapterIndex - 1, lastPage: true) }
        else if next >= pages.count {
            progress.update(manga.slug) { $0.read.insert(chapter.dir) }
            gotoChapter(target.chapterIndex + 1, lastPage: false)
        } else {
            withAnimation { pageIndex = next }
        }
    }

    // MARK: strip

    private var stripReader: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { idx, url in
                        ZoomableImage(url: url, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .id(idx)
                            .onAppear { if idx > pageIndex { pageIndex = idx } }
                    }
                }
            }
            .onTapGesture { withAnimation { showUI.toggle() } }
            .onAppear { if pageIndex > 0 { proxy.scrollTo(pageIndex, anchor: .top) } }
        }
    }

    // MARK: chrome

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: { Image(systemName: "chevron.left") }
            Text(manga.title).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(1)
            Spacer()
            Menu {
                Picker("", selection: Binding(
                    get: { target.chapterIndex },
                    set: { gotoChapter($0, lastPage: false) })) {
                    ForEach(manga.chapters.indices, id: \.self) { i in
                        Text(manga.chapters[i].label).tag(i)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(chapter.label).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                }.font(.subheadline).foregroundStyle(Theme.text).fixedSize()
            }
            Text("\(min(pageIndex + 1, pages.count))/\(pages.count)")
                .font(.caption).foregroundStyle(Theme.muted).monospacedDigit().fixedSize()
            Button { toggleNarration() } label: {
                Image(systemName: narrator.isPlaying ? "stop.circle.fill" : "speaker.wave.2.fill")
                    .foregroundStyle(narrator.isPlaying ? Theme.accent : Theme.text)
            }
            Menu {
                Picker("Mode", selection: $mode) {
                    Label("Fit page", systemImage: "rectangle.portrait").tag("page")
                    Label("Long strip", systemImage: "rectangle.portrait.arrowtriangle.2.outward").tag("strip")
                }
                Toggle("Right-to-left", isOn: $rtl)
            } label: { Image(systemName: "slider.horizontal.3") }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .onChange(of: mode) { _, m in progress.update(manga.slug) { $0.mode = m } }
        .onChange(of: rtl) { _, r in progress.update(manga.slug) { $0.rtl = r } }
    }

    private func subtitle(_ line: NarrationLine) -> some View {
        VStack(spacing: 2) {
            if let s = line.item.speaker { Text(s).font(.caption2).foregroundStyle(Theme.accent) }
            Text(line.item.text).font(.callout).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.bottom, 40).padding(.horizontal, 20)
    }

    // MARK: logic

    private func setup() {
        mode = progress.progress(manga.slug).mode
        rtl = progress.progress(manga.slug).rtl
        loadChapter(target.chapterIndex, page: target.page)
        #if DEBUG
        if ProcessInfo.processInfo.environment["MV_NARRATE"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { toggleNarration() }
        }
        #endif
    }

    private func loadChapter(_ idx: Int, page: Int) {
        guard manga.chapters.indices.contains(idx) else { return }
        target.chapterIndex = idx
        let ch = manga.chapters[idx]
        loadError = nil
        // fast path: already on disk
        if CacheManager.shared.localExists(manga.slug, ch.dir) {
            pages = store.pageURLs(manga, ch)
            pageIndex = min(max(page, 0), max(pages.count - 1, 0))
            saveProgress()
            return
        }
        // slow path: pull from iCloud, or re-download from source
        loading = true
        pages = []
        Task {
            do {
                try await CacheManager.shared.ensureLocal(manga: manga, chapter: ch)
                pages = store.pageURLs(manga, ch)
                pageIndex = min(max(page, 0), max(pages.count - 1, 0))
                loading = false
                saveProgress()
            } catch {
                loading = false
                loadError = error.localizedDescription
            }
        }
    }

    private func gotoChapter(_ idx: Int, lastPage: Bool) {
        guard manga.chapters.indices.contains(idx) else { dismiss(); return }
        narrator.stop()
        // evict the chapter we're leaving if it's read and safely in iCloud
        let leaving = chapter
        if progress.progress(manga.slug).read.contains(leaving.dir) {
            CacheManager.shared.evictIfBacked(manga.slug, leaving.dir)
        }
        loadChapter(idx, page: lastPage ? Int.max : 0)
    }

    private func toggleNarration() {
        if narrator.isPlaying { narrator.stop(); return }
        guard let narr = store.narration(manga, chapter) else { return }
        var lines: [NarrationLine] = []
        for p in narr.pages {
            for it in p.items where !(it.type == "sfx" && it.audio == nil) {
                lines.append(NarrationLine(page: p.page, item: it))
            }
        }
        guard !lines.isEmpty else { return }
        narrator.onTurnToPage = { pg in
            let i = pg - 1
            if i != pageIndex, pages.indices.contains(i) { withAnimation { pageIndex = i } }
        }
        narrator.onFinish = { }
        narrator.start(lines: lines, fromPage: pageIndex + 1) { audio in
            store.clipURL(manga, audio: audio)
        }
    }

    private func saveProgress() {
        progress.update(manga.slug) { p in
            p.lastChapter = target.chapterIndex
            p.lastPage = pageIndex
            if pageIndex >= pages.count - 1 { p.read.insert(chapter.dir) }
        }
    }
}

/// Pinch-to-zoom + double-tap image backed by a local file URL.
struct ZoomableImage: View {
    let url: URL
    var contentMode: ContentMode = .fit
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let img):
                img.resizable().aspectRatio(contentMode: contentMode)
                    .scaleEffect(scale)
                    .gesture(MagnificationGesture()
                        .onChanged { scale = min(max(lastScale * $0, 1), 4) }
                        .onEnded { _ in lastScale = scale })
                    .onTapGesture(count: 2) {
                        withAnimation { scale = scale > 1 ? 1 : 2.5; lastScale = scale }
                    }
            case .failure:
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.muted)
            default:
                ProgressView()
            }
        }
    }
}
