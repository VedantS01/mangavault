import Foundation
import SwiftUI

/// Reads the on-device library (app's Documents/Library) and tracks reading
/// progress. Layout mirrors the CLI: Library/<slug>/manifest.json, cover.jpg,
/// ch-XXXX/001.png, narration/<dir>.json + clips.
@MainActor
final class LibraryStore: ObservableObject {
    @Published var manga: [Manifest] = []
    @Published var loading = false

    let root: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    func mangaDir(_ slug: String) -> URL { root.appendingPathComponent(slug, isDirectory: true) }

    func fileURL(_ slug: String, _ components: String...) -> URL {
        var u = mangaDir(slug)
        for c in components { u.appendPathComponent(c) }
        return u
    }

    func fileURL(_ slug: String, path: String) -> URL {
        mangaDir(slug).appendingPathComponent(path)
    }

    func reload() {
        loading = true
        let root = self.root
        Task.detached(priority: .userInitiated) {
            let found = LibraryStore.scan(root: root)
            await MainActor.run {
                self.manga = found.sorted { $0.title.lowercased() < $1.title.lowercased() }
                self.loading = false
            }
        }
    }

    nonisolated static func scan(root: URL) -> [Manifest] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var out: [Manifest] = []
        for dir in entries {
            let manifest = dir.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifest),
                  let m = try? JSONDecoder().decode(Manifest.self, from: data) else { continue }
            out.append(m)
        }
        return out
    }

    func coverURL(_ m: Manifest) -> URL? {
        guard let cover = m.cover else { return nil }
        let u = fileURL(m.slug, cover)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    func pageURLs(_ m: Manifest, _ ch: Chapter) -> [URL] {
        ch.files.map { fileURL(m.slug, ch.dir, $0) }
    }

    /// Narration transcript for a chapter, if present.
    func narration(_ m: Manifest, _ ch: Chapter) -> Narration? {
        let u = fileURL(m.slug, "narration", "\(ch.dir).json")
        guard let data = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode(Narration.self, from: data)
    }

    func clipURL(_ m: Manifest, audio: String) -> URL? {
        let u = fileURL(m.slug, "narration", audio)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    func deleteManga(_ m: Manifest) {
        try? FileManager.default.removeItem(at: mangaDir(m.slug))
        reload()
    }
}

// MARK: - Reading progress (UserDefaults-backed)

struct MangaProgress: Codable {
    var lastChapter: Int?
    var lastPage: Int?
    var read: Set<String> = []   // chapter dirs marked read
    var mode: String = "page"    // page | strip
    var rtl: Bool = true
}

@MainActor
final class ProgressStore: ObservableObject {
    static let shared = ProgressStore()
    @Published private var byManga: [String: MangaProgress] = [:]
    private let key = "mangavault.progress.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: MangaProgress].self, from: data) {
            byManga = decoded
        }
    }

    func progress(_ slug: String) -> MangaProgress { byManga[slug] ?? MangaProgress() }

    func update(_ slug: String, _ mutate: (inout MangaProgress) -> Void) {
        var p = byManga[slug] ?? MangaProgress()
        mutate(&p)
        byManga[slug] = p
        if let data = try? JSONEncoder().encode(byManga) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func readCount(_ m: Manifest) -> Int {
        let p = progress(m.slug)
        return m.chapters.filter { p.read.contains($0.dir) }.count
    }
}
