import Foundation

/// WeebCentral (HTML) — full English catalogs for titles MangaDex delists.
/// Lightweight regex parsing, mirroring the Python client.
struct WeebCentralClient: MangaSource {
    let name = "weebcentral"
    private let base = "https://weebcentral.com"
    private let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile Safari/605.1.15"

    func isID(_ s: String) -> Bool {
        s.range(of: "^[0-9A-HJKMNP-TV-Z]{26}$", options: .regularExpression) != nil
    }

    func imageHeaders() -> [String: String] {
        ["User-Agent": ua, "Referer": "\(base)/"]
    }

    func search(_ query: String) async throws -> [SearchResult] {
        var comps = URLComponents(string: "\(base)/search/data")!
        comps.queryItems = [
            .init(name: "author", value: ""),
            .init(name: "text", value: query),
            .init(name: "sort", value: "Best Match"),
            .init(name: "order", value: "Ascending"),
            .init(name: "official", value: "Any"),
            .init(name: "display_mode", value: "Full Display"),
        ]
        let html = try await getText(comps.url!)
        var seen = Set<String>()
        var out: [SearchResult] = []
        let re = try NSRegularExpression(
            pattern: #"href="https://weebcentral\.com/series/([A-Z0-9]{26})/([^"]+)""#)
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let idR = Range(m.range(at: 1), in: html),
                  let slugR = Range(m.range(at: 2), in: html) else { continue }
            let id = String(html[idR])
            if seen.insert(id).inserted {
                let slug = String(html[slugR]).replacingOccurrences(of: "-", with: " ")
                out.append(SearchResult(
                    id: id, title: slug,
                    coverURL: URL(string: "https://temp.compsci88.com/cover/fallback/\(id).jpg"),
                    status: nil, year: nil))
            }
            if out.count >= 12 { break }
        }
        return out
    }

    func chapters(mangaID: String) async throws -> [RemoteChapter] {
        let html = try await getText(URL(string: "\(base)/series/\(mangaID)/full-chapter-list")!)
        let re = try NSRegularExpression(
            pattern: #"href="/chapters/([A-Z0-9]{26})".*?<span class="">([^<]+)</span>"#,
            options: [.dotMatchesLineSeparators])
        var out: [RemoteChapter] = []
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let idR = Range(m.range(at: 1), in: html),
                  let nameR = Range(m.range(at: 2), in: html) else { continue }
            let (num, title) = parseChapterName(String(html[nameR]))
            out.append(RemoteChapter(id: String(html[idR]), number: num, title: title,
                                     group: nil, pages: 0, external: false))
        }
        return out.sorted { chapterSortKey($0.number) < chapterSortKey($1.number) }
    }

    func pageURLs(chapterID: String) async throws -> [URL] {
        var comps = URLComponents(string: "\(base)/chapters/\(chapterID)/images")!
        comps.queryItems = [
            .init(name: "is_prev", value: "False"),
            .init(name: "current_page", value: "1"),
            .init(name: "reading_style", value: "long_strip"),
        ]
        let html = try await getText(comps.url!)
        let re = try NSRegularExpression(pattern: #"src="(https?://[^"]+/manga/[^"]+)""#)
        var urls: [URL] = []
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            if let r = Range(m.range(at: 1), in: html), let u = URL(string: String(html[r])) {
                urls.append(u)
            }
        }
        if urls.isEmpty { throw SourceError.badResponse }
        return urls
    }

    private func parseChapterName(_ name: String) -> (String?, String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let m = trimmed.range(of: #"^(?:Chapter|Episode)\s+([\d.]+)$"#,
                                 options: .regularExpression) {
            let num = trimmed[m].split(separator: " ").last.map(String.init)
            return (num, "")
        }
        return (nil, trimmed)
    }

    private func getText(_ url: URL) async throws -> String {
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("\(base)/", forHTTPHeaderField: "Referer")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw SourceError.badResponse }
        guard http.statusCode == 200 else { throw SourceError.http(http.statusCode) }
        return String(decoding: data, as: UTF8.self)
    }
}
