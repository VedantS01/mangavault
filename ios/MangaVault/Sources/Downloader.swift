import Foundation
import SwiftUI

@MainActor
final class Downloader: ObservableObject {
    static let shared = Downloader()

    struct Job: Identifiable {
        let id = UUID()
        var title: String
        var status: String       // running | done | error
        var detail: String
    }

    @Published var jobs: [Job] = []
    var libraryRoot: URL?
    var onLibraryChanged: (() -> Void)?
    private var tasks: [UUID: Task<Void, Never>] = [:]

    func enqueue(source sourceName: String, result: SearchResult, chapters spec: String?) {
        let job = Job(title: result.title, status: "running", detail: "starting…")
        jobs.insert(job, at: 0)
        let id = job.id
        tasks[id] = Task { await run(jobID: id, sourceName: sourceName, result: result, spec: spec) }
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        update(id, status: "error", detail: "cancelled")
    }

    private func update(_ id: UUID, status: String? = nil, detail: String? = nil) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        if let s = status { jobs[i].status = s }
        if let d = detail { jobs[i].detail = d }
    }

    private func run(jobID: UUID, sourceName: String, result: SearchResult, spec: String?) async {
        guard let root = libraryRoot else { return }
        let source = Sources.make(sourceName)
        let slug = slugify(result.title)
        let mangaDir = root.appendingPathComponent(slug)
        do {
            try FileManager.default.createDirectory(at: mangaDir, withIntermediateDirectories: true)
            update(jobID, detail: "fetching chapter list…")
            let selected = ChapterSelection(spec)
            let chapters = try await source.chapters(mangaID: result.id)
                .filter { !$0.external && selected.matches($0.number) }
            guard !chapters.isEmpty else { throw SourceError.noResults }

            // cover
            if let coverURL = result.coverURL {
                if let data = try? await fetchData(coverURL, headers: source.imageHeaders()) {
                    try? data.write(to: mangaDir.appendingPathComponent("cover.jpg"))
                }
            }

            var manifest = ManifestOut(slug: slug, title: result.title, source: sourceName,
                                       cover: "cover.jpg", chapters: [])
            // resume: keep already-downloaded chapters from an existing manifest
            let manifestURL = mangaDir.appendingPathComponent("manifest.json")
            if let data = try? Data(contentsOf: manifestURL),
               let existing = try? JSONDecoder().decode(ManifestOut.self, from: data) {
                manifest.chapters = existing.chapters
            }
            var haveDirs = Set(manifest.chapters.map { $0.dir })

            for (i, ch) in chapters.enumerated() {
                if Task.isCancelled { return }
                let dir = chapterDirName(ch.number, id: ch.id)
                if haveDirs.contains(dir) { continue }
                update(jobID, detail: "ch \(ch.number ?? "?") (\(i + 1)/\(chapters.count))")
                let urls = try await source.pageURLs(chapterID: ch.id)
                let chDir = mangaDir.appendingPathComponent(dir)
                try FileManager.default.createDirectory(at: chDir, withIntermediateDirectories: true)
                var files: [String] = []
                for (p, url) in urls.enumerated() {
                    let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
                    let name = String(format: "%03d.%@", p + 1, ext)
                    let dest = chDir.appendingPathComponent(name)
                    if !FileManager.default.fileExists(atPath: dest.path) {
                        let data = try await fetchData(url, headers: source.imageHeaders())
                        try data.write(to: dest, options: .atomic)
                    }
                    files.append(name)
                }
                manifest.chapters.append(ChapterOut(
                    id: ch.id, number: ch.number, title: ch.title, group: ch.group,
                    pages: files.count, dir: dir, files: files))
                manifest.chapters.sort { chapterSortKey($0.number) < chapterSortKey($1.number) }
                haveDirs.insert(dir)
                try writeManifest(manifest, to: manifestURL)
                onLibraryChanged?()

                // back up this chapter to iCloud (if enabled + under the cap)
                do {
                    try await CacheManager.shared.backup(slug: slug, dir: dir, files: files)
                } catch {
                    update(jobID, detail: "iCloud: \(error.localizedDescription)")
                }
            }
            update(jobID, status: "done", detail: "\(manifest.chapters.count) chapters")
            onLibraryChanged?()
        } catch {
            update(jobID, status: "error", detail: error.localizedDescription)
        }
    }

    private func writeManifest(_ m: ManifestOut, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        try enc.encode(m).write(to: url, options: .atomic)
    }

    private func fetchData(_ url: URL, headers: [String: String]) async throws -> Data {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw SourceError.http((resp as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return data
    }
}

// Encodable manifest matching the on-disk format.
private struct ManifestOut: Codable {
    var slug: String
    var title: String
    var source: String
    var cover: String
    var chapters: [ChapterOut]
}
private struct ChapterOut: Codable {
    var id: String
    var number: String?
    var title: String
    var group: String?
    var pages: Int
    var dir: String
    var files: [String]
}

struct ChapterSelection {
    private let ranges: [(Double, Double)]?
    init(_ spec: String?) {
        guard let spec, !spec.trimmingCharacters(in: .whitespaces).isEmpty else {
            ranges = nil; return
        }
        var out: [(Double, Double)] = []
        for part in spec.split(separator: ",") {
            let p = part.trimmingCharacters(in: .whitespaces)
            if p.contains("-") {
                let bits = p.split(separator: "-")
                if bits.count == 2, let lo = Double(bits[0]), let hi = Double(bits[1]) {
                    out.append((min(lo, hi), max(lo, hi)))
                }
            } else if let v = Double(p) {
                out.append((v, v))
            }
        }
        ranges = out.isEmpty ? nil : out
    }
    func matches(_ number: String?) -> Bool {
        guard let ranges else { return true }
        guard let n = number, let v = Double(n) else { return false }
        return ranges.contains { v >= $0.0 && v <= $0.1 }
    }
}

func slugify(_ title: String) -> String {
    let ascii = title.folding(options: .diacriticInsensitive, locale: .current)
    var out = ""
    var lastDash = false
    for ch in ascii.lowercased() {
        if ch.isLetter || ch.isNumber {
            out.append(ch); lastDash = false
        } else if !lastDash {
            out.append("-"); lastDash = true
        }
    }
    let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return trimmed.isEmpty ? "untitled" : trimmed
}
