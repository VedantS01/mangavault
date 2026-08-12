import Foundation

/// The durable layer: one `.cbz` per chapter in the app's iCloud Drive
/// container (`MangaVault/<slug>/<chapter>.cbz`). iCloud's on-demand model is
/// the eviction engine — `evict` drops the local copy but keeps it in iCloud,
/// `materialize` pulls it back. A small local index tracks sizes so the 2 GB
/// folder cap is enforced without slow metadata queries.
///
/// When iCloud is unavailable (not signed in, or the entitlement isn't live),
/// everything degrades to "not backed up" and the app stays local-only.
final class CloudStore {
    static let shared = CloudStore()

    let governance = CloudGovernance()
    private let lock = NSLock()
    private var index: [String: [String: Int64]] = [:]   // slug -> chapterDir -> bytes
    private let indexURL: URL

    private lazy var container: URL? = FileManager.default
        .url(forUbiquityContainerIdentifier: nil)?
        .appendingPathComponent("Documents/MangaVault", isDirectory: true)

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        indexURL = docs.appendingPathComponent("cloud-index.json")
        loadIndex()
    }

    var isAvailable: Bool { container != nil }

    // MARK: index

    private func loadIndex() {
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([String: [String: Int64]].self, from: data) {
            index = decoded
        }
    }
    private func saveIndexLocked() {
        if let data = try? JSONEncoder().encode(index) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    func folderUsedBytes() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        return index.values.reduce(0) { $0 + $1.values.reduce(0, +) }
    }

    func isBackedUp(slug: String, chapterDir: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return index[slug]?[chapterDir] != nil
    }

    func backedUp() -> [String: [String]] {
        lock.lock(); defer { lock.unlock() }
        return index.mapValues { Array($0.keys).sorted() }
    }

    func chapters(of slug: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return Array(index[slug]?.keys ?? [:].keys).sorted()
    }

    func seriesUsage() -> [String: Int64] {
        lock.lock(); defer { lock.unlock() }
        return index.mapValues { $0.values.reduce(0, +) }
    }

    func chapterUsage(of slug: String) -> [String: Int64] {
        lock.lock(); defer { lock.unlock() }
        return index[slug] ?? [:]
    }

    // MARK: paths

    private func chapterURL(_ slug: String, _ chapterDir: String) -> URL? {
        container?.appendingPathComponent("\(slug)/\(chapterDir).cbz")
    }

    // MARK: mutations

    enum CloudError: LocalizedError {
        case unavailable, capExceeded(String), io(String)
        var errorDescription: String? {
            switch self {
            case .unavailable: return "iCloud isn't available (sign in to iCloud in Settings)"
            case .capExceeded(let m): return m
            case .io(let m): return m
            }
        }
    }

    /// Governance check for a would-be upload of `size` bytes.
    func canBackup(size: Int64) -> CloudGovernance.Verdict {
        governance.decide(uploadSize: size, folderUsed: folderUsedBytes())
    }

    /// Write a chapter's .cbz into iCloud (after a cap check). Returns a warning
    /// string if we're near the cap. Throws capExceeded if it won't fit.
    @discardableResult
    func backup(slug: String, chapterDir: String, cbz: Data) throws -> String? {
        guard let dest = chapterURL(slug, chapterDir) else { throw CloudError.unavailable }
        switch canBackup(size: Int64(cbz.count)) {
        case .refuseCap(let usedGB):
            throw CloudError.capExceeded(
                String(format: "iCloud backup is at its 2 GB cap (%.2f GB used) — "
                       + "delete some chapters from iCloud to make room", usedGB))
        case .ok(let warning):
            try writeCoordinated(cbz, to: dest)
            lock.lock(); index[slug, default: [:]][chapterDir] = Int64(cbz.count); saveIndexLocked(); lock.unlock()
            return warning
        }
    }

    /// Ensure the chapter's .cbz is present locally (download from iCloud if
    /// evicted) and return its local URL. Times out after ~60s.
    func materialize(slug: String, chapterDir: String) async throws -> URL {
        guard let url = chapterURL(slug, chapterDir) else { throw CloudError.unavailable }
        let fm = FileManager.default
        if (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
            .ubiquitousItemDownloadingStatus == .current {
            return url
        }
        try? fm.startDownloadingUbiquitousItem(at: url)
        for _ in 0..<120 {  // 120 * 0.5s = 60s
            let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
                .ubiquitousItemDownloadingStatus
            if status == .current { return url }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        throw CloudError.io("timed out downloading \(chapterDir) from iCloud")
    }

    /// Drop the local copy but keep it in iCloud (the reading-cache eviction).
    func evict(slug: String, chapterDir: String) {
        guard let url = chapterURL(slug, chapterDir) else { return }
        try? FileManager.default.evictUbiquitousItem(at: url)
    }

    /// Permanently remove a chapter from iCloud (frees the folder cap).
    func delete(slug: String, chapterDir: String) throws {
        guard let url = chapterURL(slug, chapterDir) else { throw CloudError.unavailable }
        try removeCoordinated(url)
        lock.lock(); index[slug]?[chapterDir] = nil
        if index[slug]?.isEmpty == true { index[slug] = nil }
        saveIndexLocked(); lock.unlock()
    }

    func deleteRange(slug: String, chapterDirs: [String]) throws {
        for dir in chapterDirs { try delete(slug: slug, chapterDir: dir) }
    }

    func deleteSeries(slug: String) throws {
        for dir in chapters(of: slug) { try delete(slug: slug, chapterDir: dir) }
    }

    // MARK: coordinated file IO

    private func writeCoordinated(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordError: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing,
                                       error: &coordError) { dest in
            do { try data.write(to: dest, options: .atomic) } catch { thrown = error }
        }
        if let e = coordError ?? (thrown as NSError?) { throw CloudError.io(e.localizedDescription) }
    }

    private func removeCoordinated(_ url: URL) throws {
        var coordError: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting,
                                       error: &coordError) { dest in
            do { try FileManager.default.removeItem(at: dest) }
            catch { if (error as NSError).code != NSFileNoSuchFileError { thrown = error } }
        }
        if let e = coordError ?? (thrown as NSError?) { throw CloudError.io(e.localizedDescription) }
    }
}
