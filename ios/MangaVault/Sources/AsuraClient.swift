import Foundation

/// Asura Scans (manhwa) — server-rendered HTML. Search is client-filtered by
/// matching query tokens against the slug (the site returns a broad list).
struct AsuraClient: MangaSource {
    let name = "asura"
    private let base = "https://asurascans.com"
    private let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"

    func isID(_ s: String) -> Bool {
        s.range(of: "^[a-z0-9]+(-[a-z0-9]+)*-[0-9a-f]{6,10}$",
                options: .regularExpression) != nil
    }

    func search(_ query: String) async throws -> [SearchResult] {
        var comps = URLComponents(string: "\(base)/comics")!
        comps.queryItems = [.init(name: "page", value: "1"), .init(name: "name", value: query)]
        let html = try await getText(comps.url!)
        let tokens = query.lowercased().split(whereSeparator: { $0 == " " }).map(String.init)
        var seen: [String] = []
        let re = try NSRegularExpression(pattern: #"/comics/([a-z0-9-]+-[0-9a-f]{6,10})"#)
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            if let r = Range(m.range(at: 1), in: html) {
                let slug = String(html[r])
                if !seen.contains(slug) { seen.append(slug) }
            }
        }
        let scored = seen
            .map { slug in (slug, tokens.filter { slug.contains($0) }.count) }
            .filter { tokens.isEmpty || $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
        return scored.prefix(12).map { slug, _ in
            SearchResult(id: slug, title: titleFromSlug(slug), coverURL: nil,
                         status: nil, year: nil)
        }
    }

    func chapters(mangaID: String) async throws -> [RemoteChapter] {
        let html = try await getText(URL(string: "\(base)/comics/\(mangaID)")!)
        let pattern = NSRegularExpression.escapedPattern(for: mangaID) + #"/chapter/([0-9]+(?:\.[0-9]+)?)"#
        let re = try NSRegularExpression(pattern: pattern)
        var seen: [String] = []
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            if let r = Range(m.range(at: 1), in: html) {
                let num = String(html[r])
                if !seen.contains(num) { seen.append(num) }
            }
        }
        return seen.map {
            RemoteChapter(id: "\(mangaID)/chapter/\($0)", number: $0, title: "",
                          group: "Asura Scans", pages: 0, external: false)
        }.sorted { chapterSortKey($0.number) < chapterSortKey($1.number) }
    }

    func pageURLs(chapterID: String) async throws -> [URL] {
        let html = try await getText(URL(string: "\(base)/comics/\(chapterID)")!)
        let re = try NSRegularExpression(
            pattern: #"https://[a-z0-9.]*asura[a-z0-9.]*/asura-images/chapters/[^"\\\s]+?\.(?:webp|jpg|jpeg|png)"#)
        var urls: [URL] = []
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            if let r = Range(m.range, in: html), let u = URL(string: String(html[r])),
               !urls.contains(u) { urls.append(u) }
        }
        if urls.isEmpty { throw SourceError.badResponse }
        return urls
    }

    private func titleFromSlug(_ slug: String) -> String {
        let base = slug.replacingOccurrences(
            of: "-[0-9a-f]{6,10}$", with: "", options: .regularExpression)
        return base.split(separator: "-")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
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
