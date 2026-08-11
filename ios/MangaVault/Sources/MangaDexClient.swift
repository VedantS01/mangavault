import Foundation

/// Official MangaDex JSON API — no key, CORS-free, same endpoints as the CLI.
struct MangaDexClient: MangaSource {
    let name = "mangadex"
    private let api = "https://api.mangadex.org"
    private let uploads = "https://uploads.mangadex.org"

    func isID(_ s: String) -> Bool {
        s.range(of: "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$",
                options: .regularExpression) != nil
    }

    func search(_ query: String) async throws -> [SearchResult] {
        var comps = URLComponents(string: "\(api)/manga")!
        comps.queryItems = [
            .init(name: "title", value: query),
            .init(name: "limit", value: "12"),
            .init(name: "includes[]", value: "cover_art"),
            .init(name: "order[relevance]", value: "desc"),
            .init(name: "contentRating[]", value: "safe"),
            .init(name: "contentRating[]", value: "suggestive"),
        ]
        let json = try await getJSON(comps.url!)
        let data = json["data"] as? [[String: Any]] ?? []
        return data.map { m in
            let id = m["id"] as? String ?? ""
            let attrs = m["attributes"] as? [String: Any] ?? [:]
            let title = pickLang(attrs["title"]) ?? "(untitled)"
            var cover: URL?
            if let rels = m["relationships"] as? [[String: Any]] {
                for rel in rels where rel["type"] as? String == "cover_art" {
                    if let a = rel["attributes"] as? [String: Any], let f = a["fileName"] as? String {
                        cover = URL(string: "\(uploads)/covers/\(id)/\(f).256.jpg")
                    }
                }
            }
            return SearchResult(id: id, title: title, coverURL: cover,
                                status: attrs["status"] as? String, year: attrs["year"] as? Int)
        }
    }

    func chapters(mangaID: String) async throws -> [RemoteChapter] {
        var out: [RemoteChapter] = []
        var offset = 0
        while true {
            var comps = URLComponents(string: "\(api)/manga/\(mangaID)/feed")!
            comps.queryItems = [
                .init(name: "limit", value: "500"),
                .init(name: "offset", value: "\(offset)"),
                .init(name: "translatedLanguage[]", value: "en"),
                .init(name: "order[chapter]", value: "asc"),
                .init(name: "includes[]", value: "scanlation_group"),
            ] + ["safe", "suggestive", "erotica", "pornographic"].map {
                URLQueryItem(name: "contentRating[]", value: $0)
            }
            let json = try await getJSON(comps.url!)
            let data = json["data"] as? [[String: Any]] ?? []
            for ch in data {
                let attrs = ch["attributes"] as? [String: Any] ?? [:]
                out.append(RemoteChapter(
                    id: ch["id"] as? String ?? "",
                    number: attrs["chapter"] as? String,
                    title: attrs["title"] as? String ?? "",
                    group: nil,
                    pages: attrs["pages"] as? Int ?? 0,
                    external: (attrs["externalUrl"] as? String)?.isEmpty == false))
            }
            let total = json["total"] as? Int ?? 0
            offset += 500
            if offset >= total { break }
        }
        return dedupe(out)
    }

    func pageURLs(chapterID: String) async throws -> [URL] {
        let json = try await getJSON(URL(string: "\(api)/at-home/server/\(chapterID)")!)
        guard let base = json["baseUrl"] as? String,
              let chapter = json["chapter"] as? [String: Any],
              let hash = chapter["hash"] as? String,
              let files = chapter["data"] as? [String] else { throw SourceError.badResponse }
        return files.compactMap { URL(string: "\(base)/data/\(hash)/\($0)") }
    }

    // MARK: helpers

    private func pickLang(_ any: Any?) -> String? {
        guard let d = any as? [String: String] else { return nil }
        return d["en"] ?? d["ja-ro"] ?? d.values.first
    }

    private func dedupe(_ chapters: [RemoteChapter]) -> [RemoteChapter] {
        var byNum: [String: RemoteChapter] = [:]
        for ch in chapters {
            let key = ch.number ?? "oneshot:\(ch.id)"
            let usable = ch.pages > 0 && !ch.external
            if let cur = byNum[key] {
                if usable && (cur.pages == 0 || cur.external) { byNum[key] = ch }
            } else { byNum[key] = ch }
        }
        return byNum.values.sorted { chapterSortKey($0.number) < chapterSortKey($1.number) }
    }

    private func getJSON(_ url: URL) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.setValue("MangaVault-iOS/0.1", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw SourceError.badResponse }
        guard http.statusCode == 200 else { throw SourceError.http(http.statusCode) }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.badResponse
        }
        return obj
    }
}
