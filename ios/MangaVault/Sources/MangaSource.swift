import Foundation

struct SearchResult: Identifiable, Hashable {
    let id: String
    let title: String
    let coverURL: URL?
    let status: String?
    let year: Int?
}

struct RemoteChapter {
    let id: String
    let number: String?
    let title: String
    let group: String?
    let pages: Int        // 0 = unknown until pageURLs resolved
    let external: Bool
}

protocol MangaSource {
    var name: String { get }
    func isID(_ s: String) -> Bool
    func search(_ query: String) async throws -> [SearchResult]
    func chapters(mangaID: String) async throws -> [RemoteChapter]
    func pageURLs(chapterID: String) async throws -> [URL]
    /// Extra headers required when fetching page images from this source.
    func imageHeaders() -> [String: String]
}

extension MangaSource {
    func imageHeaders() -> [String: String] { [:] }
}

enum SourceError: LocalizedError {
    case http(Int), badResponse, noResults
    var errorDescription: String? {
        switch self {
        case .http(let c): return "HTTP \(c)"
        case .badResponse: return "unexpected response"
        case .noResults: return "no results"
        }
    }
}

enum Sources {
    static func make(_ name: String) -> MangaSource {
        switch name {
        case "mangadex": return MangaDexClient()
        case "asura": return AsuraClient()
        default: return WeebCentralClient()
        }
    }
    static let all = ["weebcentral", "asura", "mangadex"]
}

func chapterSortKey(_ number: String?) -> Double {
    guard let n = number, let v = Double(n) else { return -1 }
    return v
}

func chapterDirName(_ number: String?, id: String) -> String {
    guard let n = number, let v = Double(n) else { return "oneshot-\(id.prefix(8))" }
    let whole = Int(v)
    if v == Double(whole) { return String(format: "ch-%04d", whole) }
    let frac = n.contains(".") ? String(n.split(separator: ".")[1]) : "5"
    return String(format: "ch-%04d.\(frac)", whole)
}
