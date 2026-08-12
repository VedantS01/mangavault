import SwiftUI

struct MangaDetailView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject private var progress = ProgressStore.shared
    @ObservedObject private var cache = CacheManager.shared
    @Environment(\.dismiss) private var dismiss
    let manga: Manifest
    @State private var reading: ReaderTarget?
    @State private var confirmRemove = false
    @State private var backedUp: Set<String> = []

    var body: some View {
        let p = progress.progress(manga.slug)
        let resumeIdx = p.lastChapter.flatMap { manga.chapters.indices.contains($0) ? $0 : nil }

        List {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    if let url = store.coverURL(manga) {
                        AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fit) }
                            placeholder: { Color(Theme.bg2) }
                            .frame(width: 110).clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(manga.title).font(.title3.bold())
                        Text([manga.status, manga.year.map(String.init)]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(Theme.muted)
                        Text("\(manga.chapters.count) chapters · \(progress.readCount(manga)) read")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                }
                .listRowBackground(Color.clear)

                if let d = manga.description, !d.isEmpty {
                    Text(d).font(.footnote).foregroundStyle(Theme.muted)
                        .listRowBackground(Color.clear)
                }

                HStack {
                    if let idx = resumeIdx {
                        Button {
                            reading = ReaderTarget(chapterIndex: idx, page: p.lastPage ?? 0)
                        } label: {
                            Label("Continue \(manga.chapters[idx].label)", systemImage: "play.fill")
                        }.buttonStyle(.borderedProminent)
                    }
                    Button {
                        reading = ReaderTarget(chapterIndex: 0, page: 0)
                    } label: { Text(resumeIdx != nil ? "Start over" : "Start reading") }
                        .buttonStyle(.bordered)
                }
                .listRowBackground(Color.clear)
            }

            Section("Chapters") {
                ForEach(Array(manga.chapters.enumerated()), id: \.element.id) { idx, ch in
                    Button {
                        reading = ReaderTarget(chapterIndex: idx, page: 0)
                    } label: {
                        HStack(spacing: 12) {
                            Text(ch.number ?? "—").foregroundStyle(Theme.accent)
                                .frame(width: 54, alignment: .leading).monospacedDigit()
                            Text(ch.title?.isEmpty == false ? ch.title! : ch.label)
                                .foregroundStyle(p.read.contains(ch.dir) ? Theme.muted : Theme.text)
                                .lineLimit(1)
                            Spacer()
                            if store.hasNarration(manga, ch) {
                                Image(systemName: "waveform").font(.caption2).foregroundStyle(Theme.accent)
                            }
                            if backedUp.contains(ch.dir) {
                                Image(systemName: "icloud.fill").font(.caption2).foregroundStyle(Theme.accent)
                            }
                            Text("\(ch.pages)p").font(.caption).foregroundStyle(Theme.muted)
                            if p.read.contains(ch.dir) {
                                Image(systemName: "checkmark").font(.caption).foregroundStyle(Theme.good)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button { markReadUpTo(idx) } label: {
                            Label("Read to here", systemImage: "checkmark")
                        }.tint(Theme.good)
                        Button { markUnreadFrom(idx) } label: {
                            Label("Unread from here", systemImage: "circle")
                        }.tint(.orange)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if backedUp.contains(ch.dir) {
                            Button(role: .destructive) { removeFromDrive([ch.dir]) } label: {
                                Label("Remove", systemImage: "icloud.slash")
                            }
                            Button { removeFromDrive(dirsUpTo(idx)) } label: {
                                Label("Remove to here", systemImage: "icloud.slash.fill")
                            }.tint(.red)
                        } else if cache.iCloudAvailable && cache.backupEnabled {
                            Button { backup([ch]) } label: {
                                Label("Back up", systemImage: "icloud.and.arrow.up")
                            }.tint(Theme.accent)
                            Button { backup(chaptersUpTo(idx)) } label: {
                                Label("Back up to here", systemImage: "icloud.and.arrow.up.fill")
                            }.tint(.blue)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .background(Theme.bg)
        .scrollContentBackground(.hidden)
        .onAppear(perform: refreshBackup)
        .navigationTitle(manga.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button { markAllRead() } label: { Label("Mark all read", systemImage: "checkmark.circle") }
                Button(role: .destructive) { clearProgress() } label: { Label("Clear progress", systemImage: "arrow.counterclockwise") }
                Divider()
                Button(role: .destructive) { confirmRemove = true } label: { Label("Remove from library", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis.circle") }
        }
        .confirmationDialog("Remove \(manga.title)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove from device and iCloud", role: .destructive) {
                CacheManager.shared.removeManga(manga.slug)
                store.reload()
                dismiss()
            }
        } message: {
            Text("Deletes the downloaded pages here and any iCloud backup. You can download it again later.")
        }
        .fullScreenCover(item: $reading) { target in
            ReaderView(manga: manga, target: target).environmentObject(store)
        }
    }

    private func markAllRead() {
        let dirs = manga.chapters.map { $0.dir }
        progress.update(manga.slug) { p in for d in dirs { p.read.insert(d) } }
        CacheManager.shared.evictReadBackedUp(slug: manga.slug, dirs: dirs)
    }
    private func markReadUpTo(_ idx: Int) {
        let dirs = (0...idx).compactMap { manga.chapters.indices.contains($0) ? manga.chapters[$0].dir : nil }
        progress.update(manga.slug) { p in for d in dirs { p.read.insert(d) } }
        CacheManager.shared.evictReadBackedUp(slug: manga.slug, dirs: dirs)
    }
    private func markUnreadFrom(_ idx: Int) {
        progress.update(manga.slug) { p in
            for i in idx..<manga.chapters.count { p.read.remove(manga.chapters[i].dir) }
        }
    }

    // MARK: iCloud backup from the chapter list

    private func chaptersUpTo(_ idx: Int) -> [Chapter] { Array(manga.chapters.prefix(idx + 1)) }
    private func dirsUpTo(_ idx: Int) -> [String] { chaptersUpTo(idx).map { $0.dir } }

    private func refreshBackup() {
        backedUp = Set(CloudStore.shared.chapters(of: manga.slug))
    }

    private func backup(_ chapters: [Chapter]) {
        Task {
            for ch in chapters { try? await cache.backup(slug: manga.slug, chapter: ch) }
            refreshBackup()
        }
    }

    private func removeFromDrive(_ dirs: [String]) {
        let slug = manga.slug
        Task {
            await Task.detached { try? CloudStore.shared.deleteRange(slug: slug, chapterDirs: dirs) }.value
            refreshBackup()
        }
    }
    private func clearProgress() {
        progress.update(manga.slug) { p in
            p.read.removeAll(); p.lastChapter = nil; p.lastPage = nil
        }
    }
}

struct ReaderTarget: Identifiable {
    let id = UUID()
    var chapterIndex: Int
    var page: Int
}

extension LibraryStore {
    func hasNarration(_ m: Manifest, _ ch: Chapter) -> Bool {
        FileManager.default.fileExists(
            atPath: fileURL(m.slug, "narration", "\(ch.dir).json").path)
    }
}
