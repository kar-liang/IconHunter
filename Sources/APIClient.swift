import Foundation

enum APIError: LocalizedError {
    case badURL
    case http(Int)
    case empty

    var errorDescription: String? {
        switch self {
        case .badURL: return "链接格式不对"
        case .http(let code): return "请求失败（\(code)），稍后再试"
        case .empty: return "没找到这个 App，换个地区或关键词试试"
        }
    }
}

struct APIClient {
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    func search(term: String, country: String, platform: Platform) async throws -> [AppResult] {
        var comps = URLComponents(string: "https://itunes.apple.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "media", value: "software"),
            URLQueryItem(name: "entity", value: platform.entity),
            URLQueryItem(name: "limit", value: "25"),
        ]
        return try await fetch(comps)
    }

    func lookup(id: Int, country: String) async throws -> [AppResult] {
        var comps = URLComponents(string: "https://itunes.apple.com/lookup")
        comps?.queryItems = [
            URLQueryItem(name: "id", value: String(id)),
            URLQueryItem(name: "country", value: country),
        ]
        return try await fetch(comps)
    }

    func lookup(bundleId: String, country: String) async throws -> [AppResult] {
        var comps = URLComponents(string: "https://itunes.apple.com/lookup")
        comps?.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleId),
            URLQueryItem(name: "country", value: country),
        ]
        return try await fetch(comps)
    }

    /// 一次查多个 App ID（接口支持逗号分隔批量 lookup）。
    func lookupBatch(ids: [Int], country: String) async throws -> [AppResult] {
        var comps = URLComponents(string: "https://itunes.apple.com/lookup")
        comps?.queryItems = [
            URLQueryItem(name: "id", value: ids.map(String.init).joined(separator: ",")),
            URLQueryItem(name: "country", value: country),
        ]
        return try await fetch(comps)
    }

    /// 按开发者查其全部 App。
    func lookupArtist(artistId: Int, country: String, platform: Platform) async throws -> [AppResult] {
        var comps = URLComponents(string: "https://itunes.apple.com/lookup")
        comps?.queryItems = [
            URLQueryItem(name: "id", value: String(artistId)),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "entity", value: platform.entity),
            URLQueryItem(name: "limit", value: "200"),
        ]
        return try await fetch(comps)
    }

    /// 批量解析多行输入：链接/ID 走批量 lookup，Bundle ID 逐个查，关键词取搜索第一名。
    func resolveBatch(input: String, country: String, platform: Platform) async throws -> [AppResult] {
        let lines = input
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var ids: [Int] = []
        var bundleIds: [String] = []
        var keywords: [String] = []
        for line in lines {
            if let id = Self.extractAppID(from: line) {
                ids.append(id)
            } else if Self.looksLikeBundleID(line) {
                bundleIds.append(line)
            } else {
                keywords.append(line)
            }
        }

        var collected: [AppResult] = []
        if !ids.isEmpty {
            collected += (try? await lookupBatch(ids: ids, country: country)) ?? []
        }
        for bundleId in bundleIds {
            collected += (try? await lookup(bundleId: bundleId, country: country)) ?? []
        }
        for keyword in keywords {
            if let first = (try? await search(term: keyword, country: country, platform: platform))?.first {
                collected.append(first)
            }
        }

        var seen = Set<Int>()
        let deduped = collected.filter { seen.insert($0.trackId).inserted }
        if deduped.isEmpty { throw APIError.empty }
        return deduped
    }

    /// 智能解析输入：App Store 链接 / 数字 ID / Bundle ID 都能认，认不出就按关键词搜索。
    func resolve(input: String, country: String, platform: Platform) async throws -> [AppResult] {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Self.extractAppID(from: text) {
            return try await lookup(id: id, country: country)
        }
        if Self.looksLikeBundleID(text) {
            return try await lookup(bundleId: text, country: country)
        }
        return try await search(term: text, country: country, platform: platform)
    }

    func downloadIcon(_ app: AppResult, size: Int) async throws -> Data {
        guard let url = app.iconURL(size: size) else { throw APIError.badURL }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            // 1024 尺寸段个别 App 不支持，回退 512 原图
            if size != 512, let fallback = app.iconURL(size: 512) {
                let (data2, response2) = try await session.data(from: fallback)
                if let http2 = response2 as? HTTPURLResponse, http2.statusCode == 200 {
                    return data2
                }
            }
            throw APIError.http(http.statusCode)
        }
        return data
    }

    private func fetch(_ comps: URLComponents?) async throws -> [AppResult] {
        guard let url = comps?.url else { throw APIError.badURL }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw APIError.http(http.statusCode)
        }
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        let apps = decoded.results.compactMap { $0.appResult() }
            .filter { $0.artworkUrl512 != nil || $0.artworkUrl100 != nil }
        if apps.isEmpty { throw APIError.empty }
        return apps
    }

    static func extractAppID(from text: String) -> Int? {
        if let id = Int(text) { return id }
        // apps.apple.com/.../id123456789
        if let range = text.range(of: #"id(\d{5,})"#, options: .regularExpression) {
            let digits = text[range].dropFirst(2)
            return Int(digits)
        }
        return nil
    }

    static func looksLikeBundleID(_ text: String) -> Bool {
        guard !text.contains(" "), text.contains(".") else { return false }
        let parts = text.split(separator: ".")
        return parts.count >= 2 && parts.allSatisfy { $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }
    }
}
