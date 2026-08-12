import Foundation
import SwiftUI

/// The two-layer cache brain: orchestrates source ↔ local disk ↔ iCloud.
///
///  open a chapter  →  local? use it : iCloud? pull+unpack : source? download
///  after download  →  back up to iCloud if enabled and under the 2 GB cap
///  leaving a read chapter → evict the local copy *only if* it's in iCloud
///
/// When iCloud is off/unavailable everything runs local-only, unchanged.
@MainActor
final class CacheManager: ObservableObject {
    static let shared = CacheManager()

    private let cloud = CloudStore.shared
    private let defaults = UserDefaults.standard
    private let backupKey = "icloud.backup.enabled"

    let root: URL

    @Published var lastWarning: String?

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Library", isDirectory: true)
    }

    var iCloudAvailable: Bool { cloud.isAvailable }
    var backupEnabled: Bool {
        get { defaults.bool(forKey: backupKey) }
        set { defaults.set(newValue, forKey: backupKey); objectWillChange.send() }
    }
    var folderUsed: Int64 { cloud.folderUsedBytes() }
    var folderCap: Int64 { cloud.governance.folderCap }

    // MARK: local layout

    private func chapterDir(_ slug: String, _ dir: String) -> URL {
        root.appendingPathComponent(slug).appendingPathComponent(dir)
    }

    func localExists(_ slug: String, _ dir: String) -> Bool {
        let d = chapterDir(slug, dir)
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: d.path) else { return false }
        return items.contains { !$0.hasPrefix(".") }
    }

    func isBackedUp(_ slug: String, _ dir: String) -> Bool { cloud.isBackedUp(slug: slug, chapterDir: dir) }

    // MARK: ensure local (open flow)

    enum CacheError: LocalizedError {
        case unavailableOffline
        var errorDescription: String? {
            "This chapter isn't downloaded and can't be fetched right now (no iCloud copy and no connection)."
        }
    }

    /// Guarantee the chapter's images are on local disk, pulling from iCloud or
    /// re-downloading from source as needed. Returns when ready.
    func ensureLocal(manga: Manifest, chapter: Chapter) async throws {
        if localExists(manga.slug, chapter.dir) { return }

        if cloud.isBackedUp(slug: manga.slug, chapterDir: chapter.dir) {
            let cbzURL = try await cloud.materialize(slug: manga.slug, chapterDir: chapter.dir)
            try unpack(cbzURL, into: chapterDir(manga.slug, chapter.dir))
            return
        }

        // neither local nor in iCloud → re-download from the original source
        try await downloadFromSource(manga: manga, chapter: chapter)
        if backupEnabled && cloud.isAvailable {
            try? await backup(slug: manga.slug, chapter: chapter)
        }
    }

    /// Drop the local copy after reading — but only if iCloud still has it.
    func evictIfBacked(_ slug: String, _ dir: String) {
        guard cloud.isBackedUp(slug: slug, chapterDir: dir) else { return }
        try? FileManager.default.removeItem(at: chapterDir(slug, dir))
    }

    /// Evict local copies of just-marked-read chapters that are safely in
    /// iCloud (the bulk mark-as-read counterpart of evictIfBacked). Removal
    /// runs off the main thread; non-backed-up chapters are left untouched.
    func evictReadBackedUp(slug: String, dirs: [String]) {
        let backed = dirs.filter { cloud.isBackedUp(slug: slug, chapterDir: $0) }
        guard !backed.isEmpty else { return }
        let base = root.appendingPathComponent(slug)
        Task.detached(priority: .utility) {
            for d in backed {
                try? FileManager.default.removeItem(at: base.appendingPathComponent(d))
            }
        }
    }

    // MARK: backup

    /// Pack a locally-present chapter into a .cbz and upload to iCloud (subject
    /// to the cap). No-op if already backed up or iCloud is off.
    func backup(slug: String, chapter: Chapter) async throws {
        try await backup(slug: slug, dir: chapter.dir, files: chapter.files)
    }

    func backup(slug: String, dir chapterDirName: String, files: [String]) async throws {
        guard backupEnabled, cloud.isAvailable else { return }
        if cloud.isBackedUp(slug: slug, chapterDir: chapterDirName) { return }
        guard localExists(slug, chapterDirName) else { return }
        let dir = chapterDir(slug, chapterDirName)
        let names = files.isEmpty
            ? ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
            : files
        // Pack the .cbz off the main thread so the UI (progress) stays live.
        let cbz: Data? = await Task.detached(priority: .utility) {
            var entries: [(name: String, data: Data)] = []
            for name in names where !name.hasPrefix(".") {
                if let data = try? Data(contentsOf: dir.appendingPathComponent(name)) {
                    entries.append((name, data))
                }
            }
            return entries.isEmpty ? nil : ZipWriter.build(entries)
        }.value
        guard let cbz else { return }
        let warning = try cloud.backup(slug: slug, chapterDir: chapterDirName, cbz: cbz)
        if let warning { lastWarning = warning }
    }

    func removeManga(_ slug: String) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(slug))
        try? cloud.deleteSeries(slug: slug)
    }

    // MARK: helpers

    private func unpack(_ cbz: URL, into dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let archive = try ZipArchive(url: cbz)
        for entry in archive.entries {
            let data = try archive.data(for: entry)
            let name = (entry.name as NSString).lastPathComponent
            try data.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
    }

    private func downloadFromSource(manga: Manifest, chapter: Chapter) async throws {
        let source = Sources.make(manga.source ?? "weebcentral")
        let urls = try await source.pageURLs(chapterID: chapter.id)
        guard !urls.isEmpty else { throw CacheError.unavailableOffline }
        let dir = chapterDir(manga.slug, chapter.dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let headers = source.imageHeaders()
        for (i, url) in urls.enumerated() {
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
            let name = i < chapter.files.count ? chapter.files[i] : String(format: "%03d.%@", i + 1, ext)
            try data.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
    }
}
