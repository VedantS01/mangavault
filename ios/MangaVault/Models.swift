import Foundation

/// On-disk manifest, identical shape to the CLI's manifest.json so packs and
/// `mangavault serve` libraries load unchanged.
struct Manifest: Codable, Identifiable, Hashable {
    var slug: String
    var title: String
    var description: String?
    var status: String?
    var year: Int?
    var cover: String?
    var source: String?
    var chapters: [Chapter]

    var id: String { slug }

    enum CodingKeys: String, CodingKey {
        case slug, title, description, status, year, cover, source, chapters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? slug
        description = try c.decodeIfPresent(String.self, forKey: .description)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        chapters = try c.decodeIfPresent([Chapter].self, forKey: .chapters) ?? []
    }
}

struct Chapter: Codable, Identifiable, Hashable {
    var id: String
    var number: String?
    var title: String?
    var volume: String?
    var group: String?
    var pages: Int
    var dir: String
    var files: [String]

    var label: String {
        if let n = number, !n.isEmpty { return "Ch. \(n)" }
        return (title?.isEmpty == false ? title! : "Oneshot")
    }
}

// MARK: - Narration

struct Narration: Codable {
    var chapterDir: String
    var direction: String?
    var pages: [NarrationPage]

    enum CodingKeys: String, CodingKey {
        case chapterDir = "chapter_dir"
        case direction, pages
    }
}

struct NarrationPage: Codable {
    var page: Int
    var items: [NarrationItem]
}

struct NarrationItem: Codable, Identifiable {
    var panel: Int?
    var type: String
    var speaker: String?
    var text: String
    var tone: String?
    var audio: String?

    var id: String { "\(panel ?? 0)-\(text.hashValue)" }
}

/// One line to speak, flattened across pages in reading order.
struct NarrationLine: Identifiable {
    let id = UUID()
    var page: Int      // 1-based
    var item: NarrationItem
}
