import Foundation

enum PackImporter {
    /// Extract a `.zip` pack into the library root (Library/<slug>/…), returning
    /// the manga title. Runs off the main actor; reports progress via `onStatus`.
    static func importPack(at url: URL, into root: URL,
                           onStatus: @escaping (String) -> Void) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let archive = try ZipArchive(url: url)
            // locate the manifest (root or <slug>/manifest.json)
            guard let manifestEntry = archive.entries.first(where: {
                $0.name == "manifest.json" ||
                ($0.name.hasSuffix("/manifest.json") && $0.name.split(separator: "/").count == 2)
            }) else {
                throw ImportError.noManifest
            }
            let prefix = String(manifestEntry.name.dropLast("manifest.json".count))
            let manifestData = try archive.data(for: manifestEntry)
            let manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
            onStatus("Importing \(manifest.title)…")

            let fm = FileManager.default
            let members = archive.entries.filter { $0.name.hasPrefix(prefix) }
            var done = 0
            for entry in members {
                let rel = String(entry.name.dropFirst(prefix.count)) // e.g. ch-0001/001.png
                let dest = root.appendingPathComponent(manifest.slug).appendingPathComponent(rel)
                try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                let data = try archive.data(for: entry)
                try data.write(to: dest, options: .atomic)
                done += 1
                if done % 50 == 0 {
                    onStatus("\(manifest.title): \(done)/\(members.count) files")
                }
            }
            return manifest.title
        }.value
    }

    enum ImportError: LocalizedError {
        case noManifest
        var errorDescription: String? {
            "no manifest.json inside — is this a MangaVault pack?"
        }
    }
}
