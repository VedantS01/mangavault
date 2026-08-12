import SwiftUI

struct MangaDetailView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject private var progress = ProgressStore.shared
    @Environment(\.dismiss) private var dismiss
    let manga: Manifest
    @State private var reading: ReaderTarget?
    @State private var confirmRemove = false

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
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { markUnreadFrom(idx) } label: {
                            Label("Unread from here", systemImage: "circle")
                        }.tint(.orange)
                    }
                }
            }
        }
        .listStyle(.plain)
        .background(Theme.bg)
        .scrollContentBackground(.hidden)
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
